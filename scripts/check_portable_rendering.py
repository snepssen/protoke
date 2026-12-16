#!/usr/bin/env python3
"""Public, deterministic composition checks for distinct renderer backends."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from diagnostic_fixture import fixture, write, W, H, DURATION


def invoke(exe, *args):
    return subprocess.check_output([str(exe), *map(str, args)], timeout=120)


def metric(a, b):
    assert len(a) == len(b)
    ds = [abs(l - r) for i, (l, r) in enumerate(zip(a, b)) if i % 4 != 3]
    return {"rgbMeanAbsoluteError": sum(ds) / len(ds),
            "fractionRgbDifferenceOver16": sum(d > 16 for d in ds) / len(ds)}


def test_state(exe, recipe):
    at = lambda tick: json.loads(invoke(exe, recipe, "--state", tick))
    for tick, cue in [(139_999, None), (140_000, "é"), (340_000, "żó"),
                      (610_000, "é"), (830_000, None)]:
        assert at(tick)["activeCue"] == cue, (tick, cue)
    assert at(900_000)["layers"] == at(900_000)["layers"]
    doc = json.loads(recipe.read_bytes())
    doc["frameRate"] = {"numerator": 30_000, "denominator": 1001}
    other = write(recipe.with_name("fractional.json"), doc)
    state = json.loads(invoke(exe, other, "--state", 1_001_000))
    assert state["frame"] == 30
    start, onset = at(600_000), at(800_000)
    assert onset["layers"][0]["quad"]["rect"][2] > start["layers"][0]["quad"]["rect"][2] + .10
    assert at(270_000)["layers"][0]["quad"]["light"][0] > .41
    assert len(onset["layers"][1]["particles"]) > len(start["layers"][1]["particles"])
    bad = {**doc, "layers": [{"kind": "solid", "mask": "unsupported.png"}]}
    invalid = subprocess.run([exe, write(recipe.with_name("invalid.json"), bad), "--state", "0"],
                             capture_output=True)
    assert invalid.returncode and b"unsupported blend, mask or video" in invalid.stderr


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--metal-cli", type=Path)
    parser.add_argument("--reference-raw", type=Path, help="Compare uncompressed frames from another system")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--state-only", action="store_true")
    parser.add_argument("--allow-software", action="store_true")
    args = parser.parse_args()
    args.cli = args.cli.resolve()
    root = args.out.resolve()
    root.mkdir(parents=True, exist_ok=True)
    doc = fixture(root)
    sixty = write(root / "Landscape.json", doc)
    test_state(args.cli, sixty)
    if args.state_only:
        print("Portable route, anticipation, particles, Unicode cue and fractional clock checks passed.")
        return
    flags = ["--allow-software"] if args.allow_software else []
    report = json.loads(invoke(args.cli, "--probe-json", *flags))
    assert report["ready"], report
    path = root / "Vulkan or DX12 metrics.json"
    baseline = invoke(args.cli, sixty, "--output", "-", "--metrics", path, *flags)
    thirty = write(root / "Landscape 30.json", {**doc, "frameRate": {"numerator": 30, "denominator": 1}})
    half = invoke(args.cli, thirty, "--output", "-", *flags)
    frame_size = W * H * 4
    assert len(baseline) == 120 * frame_size and len(half) == 60 * frame_size
    assert all(half[i * frame_size:(i+1) * frame_size] == baseline[2*i*frame_size:(2*i+1)*frame_size] for i in range(60))
    for i in [80, 46, 11, 0, 65]:
        time = i * 1_000_000 // 60
        found = invoke(args.cli, sixty, "--frame-time", time, "--output", "-", *flags)
        assert found == baseline[i * frame_size:(i+1) * frame_size], i
    portrait = write(root / "Portrait.json", fixture(root, portrait=True))
    raw = invoke(args.cli, portrait, "--frame-time", 820_000, "--output", "-", *flags)
    assert len(raw) == frame_size and len(set(raw)) > 80
    result = {"adapter": report["renderer"], "matched30And60": 60, "matchedReverseSeek": 5,
              "fractionalFrame": 30, "gpuMetrics": json.loads(path.read_bytes()),
              "landscapeSha256": hashlib.sha256(baseline).hexdigest(),
              "portraitSha256": hashlib.sha256(raw).hexdigest()}
    if args.metal_cli or args.reference_raw:
        reference = (invoke(args.metal_cli.resolve(), sixty, "--output", "-") if args.metal_cli
                     else args.reference_raw.read_bytes())
        assert len(reference) == len(baseline)
        frames = [metric(reference[i*frame_size:(i+1)*frame_size], baseline[i*frame_size:(i+1)*frame_size])
                  for i in [0, 12, 27, 38, 48, 71, 94, 110]]
        assert max(x["rgbMeanAbsoluteError"] for x in frames) <= 6, frames
        assert max(x["fractionRgbDifferenceOver16"] for x in frames) <= .075, frames
        result["metalReference"] = frames
    (root / "BGRA-proof.raw").write_bytes(baseline)
    write(root / "conformance.json", result)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
