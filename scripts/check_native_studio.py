#!/usr/bin/env python3
"""Exercise native preview, hardware export, compatibility fallback and cancellation."""
import argparse
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import ci_check
import platform_support

ROOT = Path(__file__).resolve().parents[1]


def prepare(ready, audio, mode, **overrides):
    settings = {"tracks": [{"audio": str(audio)}], "format": "landscape", "waveform": "off",
                "separateVocals": False, "preset": "ultrafast", "accent": "#00FF00",
                "inactive": "#AAAAAA", "active": "#FFFFFF", "reuseJson": True, "visualMode": mode}
    batch = ci_check.api(ready, "api/studio/prepare", {**settings, **overrides})["jobId"]
    ci_check.result(ready, batch, {"review"})
    return batch


def check(cli, folder):
    env = ci_check.offline_environment(folder)
    env["PROTOKE_RENDER_CLI"] = str(cli)
    audio = ci_check.fixtures(folder)
    ready = folder / "ready.json"
    commands = [sys.executable, "-B", ROOT / "app.py", "--native-service", ready]
    scene = folder / "cancel.json"
    with ci_check.process(commands, env) as proc:
        ci_check.ready_file(proc, folder)
        batch = prepare(ready, audio, "still")
        request = {"jobId": batch, "track": 0, "position": 0.6}
        preview = ci_check.api(ready, "api/studio/gpu-preview", request)
        assert preview["audio"] == str(audio), preview
        assert preview["composition"]["frameRate"] == {"numerator": 60, "denominator": 1}
        # Metal uses export geometry. Only portable previews use the 540p proxy.
        assert (preview["composition"]["width"], preview["composition"]["height"]) == (1920, 1080)
        assert not (folder / "preview.mp4").exists()
        scene.write_text(json.dumps({**preview["composition"], "duration": 120_000_000}))
        cancelled = folder / "cancel.mp4"
        with subprocess.Popen([cli, scene, "--output", cancelled], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True) as renderer:
            first = renderer.stdout.readline()
            assert first.startswith("out_time_ms="), renderer.stderr.read()
            start = time.monotonic()
            renderer.terminate()
            _, error = renderer.communicate(timeout=10)
            assert renderer.returncode and not cancelled.exists(), (
                "A cancelled export was published.", renderer.returncode, cancelled.exists(), error)
            print(f"Native cancellation cleaned its staging file in {time.monotonic()-start:.3f}s")

        ci_check.api(ready, "api/studio/render", {"jobId": batch, "renderer": "native", "protectOutputs": True})
        native = ci_check.result(ready, batch, {"done"})
        assert any("Metal and the H.264 hardware encoder" in line["message"]
                   if isinstance(line, dict) else "Metal and the H.264 hardware encoder" in line
                   for line in native["log"]), native
        movie, = native["results"]
        ci_check.check_movie(movie, platform_support.find_ffmpeg(), "landscape")

        # The song keeps the look it was exported with, unless asked for another.
        kept = ci_check.api(ready, "api/studio/gpu-preview", {**request, "jobId": prepare(ready, audio, "ambient")})
        assert "ambient" not in kept["composition"]["layers"][0], kept
        # Ambient drift belongs to the framing of older projects. An arranged stage has none.
        batch = prepare(ready, audio, "ambient", visualOverride=True, compositionMode="legacy")
        preview = ci_check.api(ready, "api/studio/gpu-preview", {**request, "jobId": batch})
        assert preview["composition"]["layers"][0]["ambient"] is True, preview
        batch = prepare(ready, audio, "party", visualOverride=True, compositionMode="legacy")
        preview = ci_check.api(ready, "api/studio/gpu-preview", {**request, "jobId": batch})
        # This drives the Python studio, which keeps FFmpeg for frame motion. The native applications draw it themselves.
        assert "Shuffle with frame motion requires Compatibility." == preview["fallback"], preview
        ci_check.api(ready, "api/studio/render", {"jobId": batch, "renderer": "automatic"})
        fallback = ci_check.result(ready, batch, {"done"})
        assert any("Using the compatibility renderer" in str(line) for line in fallback["log"]), fallback
        print("Native still and ambient previews, decoded export, and frame-warp fallback verified.")
        if importlib.util.find_spec("numpy"):
            automation(cli, ready, folder)


def automation(cli, ready, folder):
    sys.path.insert(0, str(ROOT / "tests"))
    from test_visual_automation import fixture
    supplied = folder / "supplied"
    supplied.mkdir()
    audio = fixture(supplied)
    batch = prepare(ready, audio, "still", recognise=False, stemMode="supplied",
                    automationPreset="electronic", visualOverride=True)
    command = {"jobId": batch, "track": 0}
    track = ci_check.api(ready, f"api/studio/{batch}/0/track")
    assert not track["words"], track
    assert {stem["id"] for stem in track["summary"]["acousticSources"]} == {"master", "bass", "drums", "voice"}
    routes = [
        {"source": "drums", "feature": "event:transient", "layer": "image", "parameter": "scale",
         "amount": .07, "offset": -.12, "hold": .06},
        {"source": "bass", "feature": "intensity", "layer": "image", "parameter": "distortion", "amount": .7},
    ]
    curve_tool = "api/studio/automation-curve"
    curve = ci_check.api(ready, curve_tool, {**command, "route": routes[0]})
    assert not curve["raw"] and len(curve["events"]) == 4, curve
    curve = ci_check.api(ready, curve_tool, {**command, "route": routes[1]})
    assert len(curve["raw"]) == 160, curve
    before = ci_check.api(ready, "api/studio/acoustic-cache", {})
    started = time.monotonic()
    patch = ci_check.api(ready, "api/studio/automation-save",
                         {**command, "automationRoutes": routes, "automationIntensity": .65})
    elapsed = time.monotonic() - started
    assert patch["patch"]["routes"]["image"][0]["parameter"] == "scale", patch
    assert not patch["patch"]["unavailable"], patch
    after = ci_check.api(ready, "api/studio/acoustic-cache", {})
    assert before["features"] == after["features"], (before, after)
    reopened = prepare(ready, audio, "still", recognise=False)
    preview = ci_check.api(ready, "api/studio/gpu-preview", {"jobId": reopened, "track": 0, "position": 2.5})
    recipe = preview["composition"]
    assert recipe["automationIntensity"] == .65 and len(recipe["signals"]) == 2, recipe
    assert {item["stemID"] for item in recipe["signals"]} == {"drums", "bass"}
    ci_check.api(ready, "api/studio/render", {"jobId": reopened, "renderer": "native", "protectOutputs": True})
    result = ci_check.result(ready, reopened, {"done"})
    probe = platform_support.find_ffprobe(platform_support.find_ffmpeg())
    report = json.loads(subprocess.check_output([probe, "-v", "error", "-show_streams", "-of", "json",
                                                 result["results"][0]]))
    video = next(row for row in report["streams"] if row["codec_type"] == "video")
    assert (video["width"], video["height"], video["nb_frames"]) == (1920, 1080, "300"), video
    assert any(row["codec_type"] == "audio" for row in report["streams"])
    print(f"Supplied stems, independent routes, persistence and lyric-free native export verified. Route save/patch: {elapsed*1000:.1f} ms.")



def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="protoke-gpu-studio-") as directory:
        check(args.cli.resolve(), Path(directory).resolve())


if __name__ == "__main__":
    main()
