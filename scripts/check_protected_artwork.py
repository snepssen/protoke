"""Measure protected artwork and generate short directed samples with the native renderer."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app  # noqa: E402
import artwork  # noqa: E402
import director  # noqa: E402
import music_structure  # noqa: E402
import render_composition  # noqa: E402
from director_sample import excerpt  # noqa: E402


def raw_frame(cli, path, recipe, index):
    output = subprocess.check_output([cli, path, "--output", "-", "--frame", str(index)])
    return np.frombuffer(output, np.uint8).reshape((recipe["height"], recipe["width"], 4))


def png(path, bgra):
    director._png(path, bgra[..., [2, 1, 0, 3]].astype(np.float32) / 255)


def delta(a, b):
    return np.abs(a[..., :3].astype(np.int16) - b[..., :3]).mean(axis=2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("audio", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--cover", type=Path)
    parser.add_argument("--timeline", type=Path)
    parser.add_argument("--align", type=Path)
    parser.add_argument("--renderer", type=Path, required=True)
    parser.add_argument("--aesthetic", choices=director.AESTHETICS, default="elegant")
    parser.add_argument("--intensity", choices=director.INTENSITY, default="moderate")
    parser.add_argument("--creativity", choices=director.CREATIVITY, default="moderate")
    parser.add_argument("--seed", type=int, default=11)
    parser.add_argument("--at", type=float, default=62)
    parser.add_argument("--size", nargs=2, type=int, action="append")
    parser.add_argument("--seconds", type=float, default=0)
    parser.add_argument("--lyrics-ass", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    job = {"log": []}
    settings = app.studio_settings({"director": True, "stemMode": "master"})
    app.platform_support.cache_dir = lambda name="protoke": str(args.output.parent / "cache" / name)
    evidence, _ = app.prepare_evidence(job, str(args.audio), settings)
    structure = music_structure.analyse(evidence, str(args.timeline) if args.timeline else None, app.FFMPEG)
    started = time.monotonic()
    art = artwork.analyse(args.cover, args.output.parent / "cache" / "art", app.FFMPEG, app.FFPROBE,
                          args.align) if args.cover else None
    report = {"artworkSeconds": round(time.monotonic() - started, 3), "samples": {}}
    if art:
        (args.output / "artwork.json").write_text(json.dumps(art, indent=2))
    words = json.loads(args.timeline.read_text())["words"] if args.timeline else []
    duration = structure["duration"]
    for width, height in args.size or [(1920, 1080)]:
        label = f"{width}x{height}"
        plan = director.plan(structure, intensity=args.intensity, creativity=args.creativity,
                             aesthetic=args.aesthetic, seed=args.seed, words=words, acoustic=bool(args.timeline),
                             artwork=art, has_artwork=bool(args.cover), width=width, height=height)
        direction = {"plan": plan, "structure": structure, "artwork": art, "acoustic": bool(args.timeline),
                     "cache": str(args.output.parent / "cache" / "director")}
        profile = {"width": width, "height": height}
        cover = str(args.cover) if args.cover else None
        # The protected-region check isolates artwork effects from intentional lyrics.
        recipe = render_composition.recipe(profile, duration, cover, None, settings=settings, direction=direction)
        path = args.output / f"composition-{label}.json"
        path.write_text(json.dumps(recipe))
        index = round(args.at * 60)
        first = raw_frame(args.renderer, path, recipe, index)
        later = raw_frame(args.renderer, path, recipe, min(index + 60, int(duration * 60) - 1))
        png(args.output / f"frame-{label}.png", first)
        result = {"frame": index, "wholeFrameMotionMean": float(delta(first, later).mean())}
        report["samples"][label] = result
        region = None
        if art:
            protection = art["protection"]
            plate = next(layer for layer in recipe["layers"] if layer.get("asset") == protection["plate"])
            restored = next(layer for layer in recipe["layers"] if layer.get("asset") == protection["overlay"])
            backdrop = recipe["layers"][:recipe["layers"].index(plate)]
            reference = {**recipe, "layers": [*backdrop, plate]}
            reference_path = args.output / f"reference-{label}.json"
            reference_path.write_text(json.dumps(reference))
            static = raw_frame(args.renderer, reference_path, reference, index)
            # Map the source alpha through the same contain geometry as the texture.
            alpha = artwork._decode(app.FFMPEG, protection["overlay"],
                                    round(restored["rect"][2] * width), round(restored["rect"][3] * height))[..., 3]
            x = round(restored["rect"][0] * width)
            y = round(restored["rect"][1] * height)
            region = np.zeros((height, width), dtype=bool)
            region[y:y + alpha.shape[0], x:x + alpha.shape[1]] = alpha > 0.999
            # Exclude two output pixels near the edge to allow renderer filtering.
            region = artwork.blur(region.astype(np.float32), 1) > 0.999
            if not region.any():
                raise RuntimeError(f"No protected pixels were sampled at {label}.")
            for name, diff in (("protectedTemporal", delta(first, later)), ("protectedReference", delta(first, static))):
                result[name] = {"pixels": int(region.sum()), "meanRGB": float(diff[region].mean()),
                                "pixelsOverTwoRGB": int((diff[region] > 2).sum())}
                if result[name]["meanRGB"] > 0.10:
                    raise RuntimeError(f"Protected region changed at {label}: {name} {result[name]}")
            if width == 1920:
                png(args.output / "static-reference.png", static)
        if args.seconds:
            if args.lyrics_ass:
                recipe = render_composition.recipe(profile, duration, cover, str(args.lyrics_ass),
                                                   settings=settings, direction=direction)
            sample = excerpt(recipe, args.at, args.seconds)
            clip_path = args.output / f"sample-{label}.json"
            clip_path.write_text(json.dumps(sample))
            video = args.output / f"video-{label}.mp4"
            metrics = args.output / f"metrics-{label}.json"
            subprocess.run([args.renderer, clip_path, "--output", video, "--metrics", metrics],
                           stdout=subprocess.DEVNULL, check=True)
            movie = args.output / f"sample-{label}.mp4"
            subprocess.run([app.FFMPEG, "-y", "-v", "error", "-i", str(video), "-ss", str(args.at), "-t", str(args.seconds),
                            "-i", str(args.audio), "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac",
                            "-shortest", str(movie)], check=True)
            encoded = subprocess.check_output([app.FFMPEG, "-v", "error", "-i", str(movie), "-frames:v", "1",
                                               "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            decoded = np.frombuffer(encoded, np.uint8).reshape((height, width, 4))
            raw = raw_frame(args.renderer, clip_path, sample, 0)
            difference = delta(decoded, raw)
            result["encodedMeanRGB"] = float(difference.mean())
            if region is not None:
                result["encodedProtectedMeanRGB"] = float(difference[region].mean())
                png(args.output / f"decoded-{label}.png", decoded)
            video.unlink()
    (args.output / "protected-metrics.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
