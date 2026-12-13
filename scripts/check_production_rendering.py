#!/usr/bin/env python3
"""Exercise the actual tile decoder and persistent preview on a local GPU adapter."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from diagnostic_fixture import fixture, write


def invoke(command):
    return subprocess.check_output(list(map(str, command)), timeout=120)


def session(cli, scene, commands, flags=()):
    responses = []
    with subprocess.Popen([cli, scene, "--preview-session", *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        try:
            for command in commands:
                start = time.monotonic()
                child.stdin.write((json.dumps(command) + "\n").encode())
                child.stdin.flush()
                header = json.loads(child.stdout.readline())
                assert header["id"] == command["id"], header
                frame = child.stdout.read(header.get("bytes", 0))
                assert len(frame) == header.get("bytes", 0), header
                responses.append((header, frame, (time.monotonic() - start) * 1000))
            child.stdin.write(b'{"op":"close"}\n')
            child.stdin.flush()
            assert child.wait(timeout=10) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    return responses


def check(cli, out, flags):
    doc = fixture(out)
    # Fractional coordinates sample across alpha blocks and through cropped
    # edge blocks. This also covers overlapping masks and glow.
    doc["layers"][2]["values"] = {"scale": .833, "x": .013, "y": -.021, "rotation": .13,
                                  "opacity": .78, "glow": .3}
    recipe = write(out / "Production.json", doc)
    atlas = invoke([cli, recipe, "--frames", 120, "--output", "-", "--coverage", "atlas", *flags])
    metrics = {}
    for case, slots in {"escapes": 2, "resident": 65_279}.items():
        path = out / (case + ".json")
        found = invoke([cli, recipe, "--frames", 120, "--output", "-", "--coverage", "tiles",
                        "--tile-slots", slots, "--tile-epoch", 5, "--metrics", path, "--gpu-timing", *flags])
        assert atlas == found, case
        metrics[case] = json.loads(path.read_bytes())["compositor"]
        assert metrics[case]["tileUploadBytes"] > 0 and metrics[case]["tileDictionaryUploadBytes"] > 0
        assert metrics[case]["tileAtlasFallbacks"] == 0

    commands = [
        {"op": "frame", "id": 0, "time": 800_000},
        {"op": "frame", "id": 1, "time": 319_000},
        {"op": "frame", "id": 2, "time": 800_000},
        {"op": "frame", "id": 3, "time": 800_000, "intensity": 0},
        {"op": "frame", "id": 4, "time": 800_000, "size": [180, 320], "intensity": .8},
        {"op": "frame", "id": 5, "time": 800_000, "size": [320, 180]},
        {"op": "patch", "id": 6, "patch": {"signals": doc["signals"],
          "routes": {"image": [{"signal": "drum", "parameter": "scale", "combine": "add", "amount": .45}],
                     "visor": [{"signal": "bass", "parameter": "opacity", "combine": "multiply", "amount": -.4}]}}},
        {"op": "frame", "id": 7, "time": 800_000},
        {"op": "patch", "id": 8, "patch": {"signals": [], "routes": {}}},
        {"op": "frame", "id": 9, "time": -1},
        {"op": "frame", "id": 10, "time": 800_000},
    ]
    ordinary = session(cli, recipe, commands, (*flags, "--coverage", "atlas"))
    tiled = session(cli, recipe, commands, (*flags, "--coverage", "tiles", "--tile-slots", "2"))
    pixels = [frame for _, frame, _ in ordinary]
    assert [frame for _, frame, _ in tiled] == pixels
    assert pixels[0] == pixels[2] == pixels[5]
    assert pixels[0] != pixels[3] and pixels[0] != pixels[7] != pixels[10]
    assert ordinary[8][0]["patched"] and ordinary[9][0]["error"] == "PREVIEW.INVALID_FRAME"
    report = {"rawMatchedFramesPerMode": 120, "referenceSHA256": hashlib.sha256(atlas).hexdigest(),
              "gpu": metrics, "persistentMatchesAcrossTransports": 8,
              "preview": [{"id": header["id"], "time": header.get("time"), "width": header.get("width"),
                           "height": header.get("height"), "renderMilliseconds": header.get("renderMilliseconds"),
                           "clientRoundTripMilliseconds": elapsed} for header, _, elapsed in ordinary]}
    write(out / "production-conformance.json", report)
    print("Both GPU tile modes matched all 120 raw frames. Persistent seeking, resizing and live patches passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--allow-software", action="store_true")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    check(args.cli.resolve(), args.out.resolve(), ("--allow-software",) if args.allow_software else ())


if __name__ == "__main__":
    main()
