#!/usr/bin/env python3
"""Measure a frozen local recipe using complete encoded files and real GPU transfers."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import subprocess
import time

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import render_composition


def run(cli, recipe, master, ffmpeg, ffprobe, folder, mode):
    document = json.loads(recipe.read_bytes())
    movie = folder / f"{mode}.mp4"
    intermediate = folder / "native-intermediate.mp4"
    metrics = folder / f"{mode}-compositor.json"
    stderr = folder / f"{mode}-time.log"
    time_args = ["/usr/bin/time", "-lp" if sys.platform == "darwin" else "-v"]
    began = time.monotonic()
    mux_elapsed = None
    intermediate_bytes = 0
    with stderr.open("wb") as errors:
        if mode == "native":
            subprocess.run([*time_args, cli, recipe, "--output", intermediate, "--metrics", metrics,
                            "--bitrate", "12000000"], check=True, stdout=subprocess.DEVNULL, stderr=errors)
            intermediate_bytes = intermediate.stat().st_size
            mux = time.monotonic()
            subprocess.run([ffmpeg, "-v", "error", "-i", intermediate, "-i", master, "-map", "0:v",
                            "-map", "1:a", "-c:v", "copy", "-c:a", "aac", "-b:a", "320k",
                            "-movflags", "+faststart", movie], check=True)
            mux_elapsed = time.monotonic() - mux
            intermediate.unlink()
        else:
            flags = ["--coverage", "atlas"] if mode == "atlas" else [
                "--coverage", "tiles", "--tile-epoch", "60" if mode == "periodic" else "0"]
            with subprocess.Popen([*time_args, cli, recipe, "--output", "-", "--metrics", metrics, *flags],
                                  stdout=subprocess.PIPE, stderr=errors) as gpu:
                try:
                    encoder = ["-c:v", "h264_videotoolbox", "-allow_sw", "0", "-b:v", "12000000"]
                    command = render_composition.frame_pipe_command(ffmpeg, document, master, movie, encoder)
                    subprocess.run(command, stdin=gpu.stdout, stdout=subprocess.DEVNULL, check=True)
                    if gpu.wait(timeout=10) != 0:
                        raise ValueError("The compositor failed.")
                finally:
                    gpu.stdout.close()
                    if gpu.poll() is None:
                        gpu.kill()
                        gpu.wait()
    elapsed = time.monotonic() - began
    probe = subprocess.check_output([ffprobe, "-v", "error", "-show_streams", "-of", "json", movie])
    streams = {stream["codec_type"]: stream for stream in json.loads(probe)["streams"]}
    end_difference = float(streams["video"]["duration"]) - float(streams["audio"]["duration"])
    count = int(streams["video"]["nb_frames"])
    rate = document["frameRate"]
    assert count == -(-document["duration"] * rate["numerator"] // (rate["denominator"] * 1_000_000))
    assert abs(end_difference) <= rate["denominator"] / rate["numerator"]
    native = json.loads(metrics.read_bytes())
    peak = re.search(r"^\s*(\d+)\s+maximum resident set size", stderr.read_text(), re.M)
    return {"mode": mode, "wallSeconds": elapsed, "effectiveFps": count / elapsed, "frames": count,
            "endDifferenceMs": end_difference * 1000, "outputBytes": movie.stat().st_size,
            "intermediateEncodedBytes": intermediate_bytes, "muxSeconds": mux_elapsed,
            "rendererPeakRSS": int(peak[1]) if peak else None, "measurements": native}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("cli", "recipe", "master", "out"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--ffmpeg", required=True)
    parser.add_argument("--ffprobe", required=True)
    parser.add_argument("--modes", nargs="+", choices=("native", "atlas", "initial", "periodic"), required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for mode in args.modes:
        result = run(args.cli.resolve(), args.recipe.resolve(), args.master.resolve(),
                     args.ffmpeg, args.ffprobe, args.out, mode)
        (args.out / f"{mode}-export.json").write_text(json.dumps(result, indent=2))
        print(f"{mode} {result['wallSeconds']:.2f} seconds at {result['effectiveFps']:.1f} fps", flush=True)


if __name__ == "__main__":
    main()
