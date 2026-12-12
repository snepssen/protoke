"""Portable render recipes extracted from prepared Protoke projects."""
from __future__ import annotations

import math
import os
from pathlib import Path
import sys

import video_effects
import visual_automation


def executable():
    path = os.environ.get("PROTOKE_RENDER_CLI")
    return path if sys.platform == "darwin" and path and os.access(path, os.X_OK) else None


def incompatible(settings, duration):
    if not executable():
        return "Native GPU rendering is unavailable on this system."
    if settings.get("visualMode", "ambient") == "party":
        controls = settings.get("motionControls")
        if settings.get("extremeMode") or not controls or controls.get("frame"):
            return "Selected frame warps or Extreme Strobe require Compatibility."
    if not duration or not 0 < duration <= 43_200:
        return "The audio duration is outside the native renderer’s range."
    return None


def text_cues(words, duration):
    """Retain the approved highlight range in portable UTF-8 coordinates."""
    result = []
    end_of_media = round(duration * 1_000_000)
    for index, word in enumerate(words):
        if not word.get("timing_reliable", True):
            continue
        text = word["text"]
        default = {"prefix": "", "active": text, "start": word["start"], "end": word["end"]}
        for unit in word.get("karaokeUnits") or [default]:
            start = max(0, round(unit["start"] * 1_000_000))
            end = min(end_of_media, round(unit["end"] * 1_000_000))
            if start < end:
                result.append({"word": index, "text": text, "start": start, "end": end,
                               "offset": len(unit["prefix"].encode("utf-8")),
                               "length": len(unit["active"].encode("utf-8"))})
    return sorted(result, key=lambda cue: cue["start"])


def recipe(profile, duration, cover, lyrics, face=None, equaliser=None, *, audio=None,
           fps=60, seed=17, stress=False, words=(), settings=None, evidence=None, analysis=None):
    layers = [{"kind": "image", "asset": str(Path(cover).resolve())}]
    signals = []
    if stress:
        layers[0].update(values={"scale": 1.12, "blur": 3.2, "distortion": 1.8, "glow": 1.0},
                         routes=[{"signal": "bass", "parameter": "scale", "combine": "add", "amount": .12},
                                 {"signal": "drums", "parameter": "rotation", "combine": "add", "amount": .09}])
        for number, name in enumerate(("master", "vocals", "drums", "bass", "instrument")):
            signals.append({"id": name, "stem": name, "feature": "amplitude", "values": [
                {"time": i * 120_000, "value": ((i * (11 + number * 2) + number) % 17) / 17}
                for i in range(1 + round(duration / 0.12))]})
        for i in range(8):
            layers.append({"kind": "image", "asset": layers[0]["asset"],
                           "rect": [0.09 + i * .106, .14 + (i % 3) * .19, .23, .25],
                           "values": {"rotation": i * .13, "opacity": .41, "glow": 1.9, "blur": 2 + i * .27},
                           "routes": [{"signal": "vocals", "parameter": "y", "combine": "add", "amount": .085},
                                      {"signal": "instrument", "parameter": "distortion", "combine": "add", "amount": 1.7}]})
        layers.append({"kind": "particles", "color": [.68, .87, 1, .53],
                       "routes": [{"signal": "master", "parameter": "opacity", "combine": "multiply", "amount": .33},
                                  {"signal": "drums", "parameter": "emission", "combine": "multiply", "amount": .42}]})
    for kind, asset in (("waveform", equaliser), ("visor", face), ("text", lyrics)):
        if asset:
            layers.append({"kind": kind, "asset": str(Path(asset).resolve())})
    settings = settings or {}
    preset = settings.get("automationPreset", "off")
    active = preset in visual_automation.PRESETS[1:] or bool(settings.get("automationRoutes"))
    effect = layers[0]
    values = {}
    if active:
        values.update(scale=1.045, vignette=.15)
        if preset in {"cinematic", "winter", "vocalist"}:
            effect["ambient"] = True
        emission = {"winter": .55, "cinematic": .13, "electronic": .13, "industrial": .13,
                    "instrumental": .13}.get(preset, 0)
        layers.insert(1, {"kind": "particles", "color": [.85, .91, 1, .32],
                          "values": {"emission": emission, "fall": .48 if preset == "winter" else -.95}})
    mode = settings.get("visualMode")
    if mode == "ambient" and preset != "reduced-motion":
        effect["ambient"] = True
        values["saturation"] = .05
    compiled_routes = {}
    unavailable = []
    if active and evidence:
        prepared_signals, compiled_routes, unavailable = visual_automation.compile_routes(evidence, settings)
        signals.extend(prepared_signals)
    if mode == "party" and analysis and settings.get("motionControls"):
        light, hue = legacy_lighting(analysis, settings["motionControls"])
        if light:
            effect.setdefault("curves", {})["light"] = light
        if hue:
            values["hue"] = 0
            values["saturation"] = .34 * settings["motionControls"]["hueStrength"]
            effect.setdefault("curves", {})["hue"] = hue
    accent = video_effects._hex(settings.get("accent"))
    effect["lightColor"] = [int(accent[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    if values:
        effect.setdefault("values", {}).update(values)
    for layer in layers:
        if routes := compiled_routes.get(layer["kind"]):
            layer.setdefault("routes", []).extend(sorted(routes, key=lambda route: route["priority"]))
    result = {"version": 1, "width": profile["width"], "height": profile["height"],
              "duration": round(duration * 1_000_000), "frameRate": {"numerator": fps, "denominator": 1},
              "seed": seed, "layers": layers}
    if signals:
        result["signals"] = signals
    if active:
        result["automationIntensity"] = settings.get("automationIntensity", 1)
        result["automationUnavailable"] = unavailable
    if words:
        result["cues"] = text_cues(words, duration)
    if audio:
        result["audio"] = str(Path(audio).resolve())
    return result


def legacy_lighting(analysis, controls):
    """Reuse the legacy audio timeline and sample-and-hold colour control."""
    light, hue = [], []
    def append(points, microseconds, value):
        if points and microseconds == points[-1]["time"]:
            points[-1]["value"] = value
        elif not points or microseconds > points[-1]["time"]:
            points.append({"time": microseconds, "value": value})

    for line in video_effects.party_command_script(analysis.strength, analysis.beats,
                                                   beat_offset=analysis.beat_offset, controls=controls).splitlines():
        stamp, commands = line[:-1].split(" ", 1)
        time = round(float(stamp) * 1e6)
        for command in commands.split(", "):
            name, _, raw = command.split()
            value = float(raw)
            if name == "blend@lights":
                append(light, time, value * .18)
            if name == "hue@party":
                append(hue, max(0, time - 1), hue[-1]["value"] if hue else 0)
                append(hue, time, math.radians(value) * controls["hueStrength"])
    return light, hue
