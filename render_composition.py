"""Portable render recipes extracted from prepared Protoke projects."""
from __future__ import annotations

from functools import lru_cache
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import implementations
import party_motion
import video_effects
import visual_automation


def executable():
    """The native Metal executable. Preserve the existing macOS launch contract."""
    path = os.environ.get("PROTOKE_RENDER_CLI")
    return path if sys.platform == "darwin" and path and os.access(path, os.X_OK) else None


def portable_executable():
    configured = os.environ.get("PROTOKE_PORTABLE_RENDER")
    if configured:
        return configured if os.access(configured, os.X_OK) else None
    if sys.platform == "darwin":
        return None
    root = Path(__file__).resolve().parent
    name = "protoke-render.exe" if os.name == "nt" else "protoke-render"
    local = [root.parent / "App" / name, root / "portable" / "target" / "release" / name]
    return next((str(path) for path in local if os.access(path, os.X_OK)), None) or shutil.which(name)


@lru_cache(maxsize=8)
def renderer_probe(path, backend, selector, software):
    try:
        process = subprocess.run([path, "--probe-json"], capture_output=True, check=True, timeout=12)
        response = json.loads(process.stdout)
        if response.get("contract") != 1 or response.get("backend") != backend:
            raise ValueError("renderer contract mismatch")
        return response
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        return {"ready": False, "backend": backend, "problem": f"Native renderer capability probe failed. {exc}"}


def capabilities():
    if path := executable():
        return renderer_probe(path, "metal", None, None)
    if path := portable_executable():
        return renderer_probe(path, "webgpu", os.environ.get("PROTOKE_GPU_ADAPTER"),
                              os.environ.get("PROTOKE_GPU_SOFTWARE"))
    return {"ready": False, "backend": "compatibility", "problem": "A native compositor is unavailable on this system."}


def selected_renderer():
    if path := executable():
        return "metal", path
    if path := portable_executable():
        if capabilities()["ready"]:
            return "webgpu", path
    return None, None


def frame_pipe_command(ffmpeg, profile, audio, output, encoder, *, start=None, length=None):
    width, height = profile["width"], profile["height"]
    rate = profile["frameRate"]
    command = [ffmpeg, "-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-video_size", f"{width}x{height}",
               "-framerate", f'{rate["numerator"]}/{rate["denominator"]}', "-i", "pipe:0"]
    if start is not None:
        command += ["-ss", f"{start:.6f}", "-t", f"{length:.6f}"]
    command += ["-i", audio, "-map", "0:v:0", "-map", "1:a:0", *encoder,
                "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
                "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart",
                "-progress", "pipe:1", "-nostats", "-loglevel", "error", output]
    return command


SOFTWARE_ENCODER = ("-vf", "scale=out_color_matrix=bt709,format=yuv420p", "-c:v", "libx264",
                    "-preset", "veryfast", "-b:v", "12000000")


def hardware_candidates(codec):
    if sys.platform == "win32":
        yield f"{codec}_mf", [], ["-hw_encoding", "1", "-pix_fmt", "nv12"], "nv12"
    if sys.platform.startswith("linux"):
        nodes = sorted(Path("/dev/dri").glob("renderD*"))
        if not nodes:
            yield f"{codec}_vaapi", None, [], "nv12"
        for node in nodes:
            yield f"{codec}_vaapi", ["-vaapi_device", str(node)], ["-vf", "format=nv12,hwupload"], "nv12"
    if sys.platform.startswith("linux") or sys.platform == "win32":
        yield f"{codec}_nvenc", [], ["-pix_fmt", "yuv420p"], "yuv420p"


@lru_cache(maxsize=4)
def listed_encoders(ffmpeg):
    if not ffmpeg:
        return set()
    try:
        proc = subprocess.run([ffmpeg, "-hide_banner", "-encoders"], capture_output=True,
                              text=True, timeout=5, check=True)
        return {parts[1] for line in proc.stdout.splitlines()
                if len(parts := line.split()) >= 2 and parts[0].startswith("V") and len(parts[0]) == 6}
    except (OSError, subprocess.SubprocessError):
        return set()


@lru_cache(maxsize=32)
def encoder_trials(ffmpeg, ffprobe, codec, width, height, fps):
    results = []
    if not ffmpeg or not ffprobe:
        return results
    for name, setup, options, pixel in hardware_candidates(codec):
        state = "not-listed"
        if name in listed_encoders(ffmpeg):
            state = "no-device" if setup is None else "initialisation-failed"
            if setup is not None:
                try:
                    with tempfile.TemporaryDirectory(prefix="protoke-encoder-trial-") as directory:
                        video = Path(directory) / "probe.mp4"
                        # Probe the same BGRA input and conversion as the app.
                        raw = bytes(width * height * 8)
                        subprocess.run([ffmpeg, "-v", "error", *setup, "-f", "rawvideo", "-pix_fmt", "bgra",
                                        "-s", f"{width}x{height}", "-r", str(fps), "-i", "pipe:0",
                                        *options, "-c:v", name, "-frames:v", "2", str(video)],
                                       input=raw, capture_output=True, timeout=8, check=True)
                        state = "file-unverified"
                        trial = subprocess.run([ffprobe, "-v", "error", "-select_streams", "v:0", "-count_frames",
                                                "-show_entries", "stream=codec_name,width,height,nb_read_frames",
                                                "-of", "json", str(video)], timeout=4, check=True, capture_output=True)
                        streams = json.loads(trial.stdout).get("streams", [])
                        if len(streams) == 1 and streams[0].get("nb_read_frames") == "2" and (
                                streams[0].get("codec_name"), streams[0].get("width"), streams[0].get("height")
                                ) == (codec, width, height):
                            state = "valid-file"
                except subprocess.TimeoutExpired:
                    state = "timed-out"
                except (OSError, subprocess.SubprocessError, ValueError):
                    pass
        results.append(({"encoder": name, "state": state, "pixelFormat": pixel,
                         "width": width, "height": height, "fps": fps}, setup, ["-c:v", name, *options]))
    return results


def encoder_capabilities(ffmpeg, ffprobe):
    return [result for codec in ("h264", "hevc")
            for result, _, _ in encoder_trials(ffmpeg, ffprobe, codec, 128, 128, 30)]


_ENCODER_FAILED = set()


def mark_encoder_failed(name, width, height, fps):
    if len(_ENCODER_FAILED) >= 32:
        _ENCODER_FAILED.clear()
    _ENCODER_FAILED.add((name, width, height, fps))


def probe_encoder(ffmpeg, codec="h264", width=128, height=128, fps=30, *, ffprobe=None):
    """Choose a device only after generating and decoding a two-frame trial."""
    for result, setup, flags in encoder_trials(ffmpeg, ffprobe, codec, width, height, fps):
        name = result["encoder"]
        if result["state"] == "valid-file" and (name, width, height, fps) not in _ENCODER_FAILED:
            return name, setup, flags
    return None


def incompatible(settings, duration):
    if not (report := capabilities()).get("ready"):
        return report.get("problem") or "Native GPU rendering is unavailable on this system."
    # the automatic director replaces Party motion with its own scene plan, so Party's limits don't apply
    if settings.get("visualMode", "ambient") == "party" and not settings.get("director"):
        controls = settings.get("motionControls")
        if settings.get("extremeMode"):
            return "Extreme Strobe requires Compatibility."
        if not controls or controls.get("frame"):
            selected = settings.get("partyEffect", "shuffle")
            label = party_motion.EFFECT_LABELS.get(selected, "Frame warping")
            if selected == "shuffle":
                return "Shuffle with frame motion requires Compatibility."
            return f"{label} requires Compatibility."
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
           fps=60, seed=17, stress=False, words=(), settings=None, evidence=None, analysis=None, direction=None):
    implementations.used("Composition", implementations.PYTHON)
    settings = settings or {}
    manually_driven = (settings.get("automationPreset","off") != "off" or bool(settings.get("automationRoutes"))
                       or settings.get("visualMode") == "party")
    configured_stage = bool(direction and direction["plan"].get("still"))
    if direction and (settings.get("director") or configured_stage and not manually_driven):
        return directed_recipe(profile, duration, cover, lyrics, face, equaliser, direction,
                               audio=audio, fps=fps, words=words)
    if configured_stage:
        import director
        layers = director.stage_layers(direction["plan"]["layout"],cover,direction.get("artwork"))
    else:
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


# compile_plan uses the per-render lyric, face and equaliser files only to
# decide whether their layers exist and to write their resolved paths. Each
# preview writes them to a new folder, so the plan is compiled once with
# stand-in paths and the real ones are filled in (a font or colour edit then
# reuses the compiled camera, light and accent curves).
# Resolved, because compiling resolves them too: on Windows that adds a drive.
_STAND_INS = {name: str(Path(f"/__protoke-{name}__").resolve()) for name in ("lyrics", "face", "equaliser")}
_COMPILED = {}


def compiled_plan(direction, cover, lyrics, face, equaliser, duration):
    """`director.compile_plan(...)` for this direction, reusing an identical earlier compilation."""
    import copy
    import director
    import director_inputs
    import native_director
    given = {"lyrics": lyrics, "face": face, "equaliser": equaliser}
    stand = {name: _STAND_INS[name] if path else None for name, path in given.items()}
    cover = str(Path(cover).resolve()) if cover else None
    def compile_now(paths):
        given = dict(cover=cover, artwork=direction.get("artwork"), acoustic=direction.get("acoustic"),
                     cache=direction["cache"], duration=duration, **paths)
        answer = native_director.compile_plan(direction["plan"], direction["structure"], **given)
        if direction["cache"]:                      # without it this is the plain composition, not a plan
            implementations.choose("Director planning", answer)
        return answer or director.compile_plan(direction["plan"], direction["structure"], **given)
    try:
        key = director_inputs.identity([direction["plan"], direction["structure"], cover, direction.get("artwork"),
                                        direction.get("acoustic"), str(direction["cache"]), duration,
                                        sorted(name for name, path in stand.items() if path)])
    except (TypeError, ValueError):
        return compile_now(given)
    entry = _COMPILED.get(key)
    if entry is None or not all(Path(layer["asset"]).is_file() for layer in entry[0]
                                if layer.get("asset") and layer["asset"] not in _STAND_INS.values()):
        entry = compile_now(stand)
        _COMPILED.pop(next(iter(_COMPILED)), None) if len(_COMPILED) >= 4 else None
        _COMPILED[key] = entry
    real = {_STAND_INS[name]: str(Path(path).resolve()) for name, path in given.items() if path}
    layers = copy.deepcopy(entry[0])
    for layer in layers:
        if layer.get("asset") in real:
            layer["asset"] = real[layer["asset"]]
    return layers, entry[1]


def directed_recipe(profile, duration, cover, lyrics, face, equaliser, direction, *, audio=None, fps=60, words=()):
    """The creative director's scene plan compiled to recipe v1 (shared by preview and export)."""
    plan = direction["plan"]
    layers, signals = compiled_plan(direction, cover, lyrics, face, equaliser, duration)
    result = {"version": 1, "width": profile["width"], "height": profile["height"],
              "duration": round(duration * 1_000_000), "frameRate": {"numerator": fps, "denominator": 1},
              "seed": int(plan["seed"]) % 4_294_967_295, "layers": layers[-64:]}
    if signals:
        result["signals"] = signals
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
