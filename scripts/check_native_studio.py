#!/usr/bin/env python3
"""Exercise native preview, hardware export, compatibility fallback and cancellation."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import ci_check
import platform_support

ROOT = Path(__file__).resolve().parents[1]


def prepare(ready, audio, mode):
    settings = {"tracks": [{"audio": str(audio)}], "format": "landscape", "waveform": "off",
                "separateVocals": False, "preset": "ultrafast", "accent": "#00FF00",
                "inactive": "#AAAAAA", "active": "#FFFFFF", "reuseJson": True, "visualMode": mode}
    batch = ci_check.api(ready, "api/studio/prepare", settings)["jobId"]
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
        assert preview["composition"]["height"] == 540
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

        batch = prepare(ready, audio, "ambient")
        preview = ci_check.api(ready, "api/studio/gpu-preview", {**request, "jobId": batch})
        assert "Ambient motion" in preview["fallback"], preview
        ci_check.api(ready, "api/studio/render", {"jobId": batch, "renderer": "automatic"})
        fallback = ci_check.result(ready, batch, {"done"})
        assert any("Using the compatibility renderer" in str(line) for line in fallback["log"]), fallback
        print("Native preview recipe, decoded export, and unsupported-case compatibility verified.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="protoke-gpu-studio-") as directory:
        check(args.cli.resolve(), Path(directory).resolve())


if __name__ == "__main__":
    main()
