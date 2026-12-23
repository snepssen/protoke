#!/usr/bin/env python3
"""Freeze or verify Protoke's rendered visual baseline (development tool).

Renders fixed frames of reference recipes with the native `protokerender`
and records a SHA-256 of each raw BGRA frame. `verify` re-renders and reports
every frame whose pixels changed. The recipes and media live on the research
SSD; only the small manifest is committed.

    PROTOKE_RUNS=/path/to/Research/Protoke/runs \
    visual_baseline.py freeze  --render PATH --manifest research/e29/visual-baseline.json
    visual_baseline.py verify  --render PATH --manifest research/e29/visual-baseline.json [--png DIR]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

# The research runs folder holding the reference recipes and media.
RUNS = Path(os.environ.get("PROTOKE_RUNS", "runs"))

# name -> (recipe, what it protects)
CASES = {
    "artwork-mom-two-line": (RUNS / "e27/full/composition.json",
                             "Maybe One More full-frame artwork, protected title, two-line default"),
    "artwork-one-line": (RUNS / "e27/first-surface/proof/one-line.json", "one-line karaoke"),
    "artwork-two-line": (RUNS / "e27/first-surface/proof/two-line.json", "two-line karaoke"),
    "protogen-matrix-curved": (RUNS / "e27/first-surface/proof/matrix-black.json",
                               "curved Matrix on black, invisible visor, turning head"),
    "hybrid-curved": (RUNS / "e27/first-surface/proof/hybrid.json", "deliberate Hybrid composition"),
    "director-electronic": (RUNS / "e27/first-surface/proof/electronic.json", "Auto Director electronic"),
    "director-elegant": (RUNS / "e27/first-surface/proof/elegant.json", "Auto Director elegant"),
    "for-posting-flat": (RUNS / "e29/glow/flat.json", "For Posting flat Matrix, asymmetric smile"),
    "for-posting-curved": (RUNS / "e29/glow/curved.json", "For Posting curved Matrix glow"),
}


def frames_for(recipe: dict) -> list[int]:
    rate = recipe["frameRate"]
    total = recipe["duration"] * rate["numerator"] // (rate["denominator"] * 1_000_000)
    return sorted({0, total // 10, total // 2, (total * 9) // 10, max(0, total - 1)})


def render(binary: str, recipe: Path, frame: int, size: tuple[int, int]) -> bytes:
    out = subprocess.run([binary, str(recipe), "--output", "-", "--frame", str(frame)],
                         capture_output=True, check=True).stdout
    expected = size[0] * size[1] * 4
    if len(out) != expected:
        raise RuntimeError(f"{recipe.name} frame {frame}: {len(out)} bytes, expected {expected}")
    return out


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save_png(raw: bytes, size: tuple[int, int], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgra",
                    "-s", f"{size[0]}x{size[1]}", "-i", "-", "-frames:v", "1", str(path)],
                   input=raw, check=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=("freeze", "verify"))
    ap.add_argument("--render", required=True)
    ap.add_argument("--manifest", required=True, type=Path)
    ap.add_argument("--png", type=Path, help="write each rendered frame as PNG here")
    ap.add_argument("--only", nargs="*", help="limit to these case names")
    args = ap.parse_args()

    if args.mode == "freeze":
        manifest = {"renderer": sha(Path(args.render)), "cases": {}}
    else:
        manifest = json.loads(args.manifest.read_text())
    changed = 0
    for name, (path, purpose) in CASES.items():
        if args.only and name not in args.only:
            continue
        recipe = json.loads(path.read_text())
        size = (recipe["width"], recipe["height"])
        if args.mode == "freeze":
            entry = {"recipe": str(path.relative_to(RUNS)), "recipeSHA256": sha(path),
                     "purpose": purpose, "frames": {}}
            for frame in frames_for(recipe):
                raw = render(args.render, path, frame, size)
                # A frame must render identically twice before it can be a baseline.
                if render(args.render, path, frame, size) != raw:
                    raise RuntimeError(f"{name} frame {frame} is not deterministic")
                entry["frames"][str(frame)] = hashlib.sha256(raw).hexdigest()
                if args.png:
                    save_png(raw, size, args.png / f"{name}-{frame}.png")
            manifest["cases"][name] = entry
            print(f"froze {name}: {len(entry['frames'])} frames")
            continue
        entry = manifest["cases"].get(name)
        if entry is None:
            continue
        if sha(path) != entry["recipeSHA256"]:
            print(f"RECIPE CHANGED {name}: {path}")
            changed += 1
            continue
        for frame, digest in entry["frames"].items():
            raw = render(args.render, path, int(frame), size)
            same = hashlib.sha256(raw).hexdigest() == digest
            if not same:
                changed += 1
            if args.png and not same:
                save_png(raw, size, args.png / f"{name}-{frame}.png")
            print(f"{'same   ' if same else 'CHANGED'} {name} frame {frame}")
    if args.mode == "freeze":
        args.manifest.parent.mkdir(parents=True, exist_ok=True)
        args.manifest.write_text(json.dumps(manifest, indent=1) + "\n")
    else:
        print(f"{changed} changed")
    return 1 if changed else 0


if __name__ == "__main__":
    sys.exit(main())
