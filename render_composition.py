"""Portable render recipes extracted from prepared Protoke projects."""
from __future__ import annotations

import os
from pathlib import Path
import sys


def executable():
    path = os.environ.get("PROTOKE_RENDER_CLI")
    return path if sys.platform == "darwin" and path and os.access(path, os.X_OK) else None


def incompatible(settings, duration):
    if not executable():
        return "Native GPU rendering is unavailable on this system."
    if settings.get("visualMode", "ambient") != "still":
        return "Ambient motion and Motion & Light effects use the compatibility renderer."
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
           fps=60, seed=17, stress=False, words=()):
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
    result = {"version": 1, "width": profile["width"], "height": profile["height"],
              "duration": round(duration * 1_000_000), "frameRate": {"numerator": fps, "denominator": 1},
              "seed": seed, "layers": layers}
    if signals:
        result["signals"] = signals
    if words:
        result["cues"] = text_cues(words, duration)
    if audio:
        result["audio"] = str(Path(audio).resolve())
    return result
