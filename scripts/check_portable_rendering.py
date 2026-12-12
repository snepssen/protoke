#!/usr/bin/env python3
"""Public, deterministic composition checks for distinct renderer backends."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import zlib

W, H = 320, 180
DURATION = 2_000_000


def png(path, width, height):
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows.extend((45 + x % 137, 45 + y % 105, 65 + (x // 13 * 23 + y // 11 * 7) % 147))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(bytes(rows))) + chunk(b"IEND", b""))


def ass(path, dialogue, font="DejaVu Sans"):
    header = f"""[Script Info]
ScriptType: v4.00+
PlayResX: 640
PlayResY: 360
ScaledBorderAndShadow: yes
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Lyric,{font},24,&H0000FFFF,&H00AAAAAA,&H00000000,&H55000000,0,0,0,0,100,100,0,0,1,1.4,1,2,18,18,15,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    path.write_text(header + "\n".join(f"Dialogue: {line}" for line in dialogue) + "\n", encoding="utf-8")


def fixture(root, portrait=False, fps=60):
    root.mkdir(parents=True, exist_ok=True)
    png(root / "Artwork.png", W, H)
    ass(root / "Sung.ass", [
        r"0,0:00:00.15,0:00:01.35,Lyric,,0,0,0,,{\an8\pos(320,25)\kf40}Árvíz {\kf40}żółć {\kf40}écho",
        r"0,0:00:00.26,0:00:01.88,Lyric,,0,0,0,,{\an8\pos(320,55)}Zażółć gęślą jaźń · עברית · Ελληνικά",
        r"0,0:00:00.40,0:00:01.95,Lyric,,0,0,0,,{\an2\pos(320,327)}English · á é ő ű · ą ę ł",
    ])
    ass(root / "Visor.ass", [
        r"0,0:00:00.12,0:00:01.85,Lyric,,0,0,0,,{\an7\pos(170,108)\bord5\blur5\1c&HFFC039&\3c&H88A71F&\p1}m 0 42 b 47 -10 84 -3 116 38 l 100 48 b 69 18 42 17 10 54 m 160 42 b 207 -10 244 -3 276 38 l 260 48 b 229 18 202 17 170 54",
        r"1,0:00:00.35,0:00:00.95,Lyric,,0,0,0,,{\an7\pos(212,157)\bord2\1c&HFFC039&\p1}m 0 15 b 68 56 119 56 211 15 b 158 81 53 89 0 15",
        r"1,0:00:00.95,0:00:01.72,Lyric,,0,0,0,,{\an7\pos(212,175)\bord2\1c&HFFD842&\p1}m 0 12 b 68 45 119 45 211 12 b 156 54 53 70 0 12",
    ])
    signals = {
        "drum": ("drums", "hit", [(0, 0), (600_000, 0), (800_000, 1), (960_000, 0)]),
        "bass": ("bass", "smoothed", [(0, 0), (170_000, 0), (310_000, .65), (1_450_000, 1), (1_900_000, 0)]),
        "anticipation": ("vocals", "entranceLead", [(0, 0), (180_000, 0), (270_000, 1), (600_000, 0)]),
    }

    def route(signal, parameter, amount, combine="add", automated=False):
        return dict(signal=signal, parameter=parameter, amount=amount, combine=combine, automated=automated)

    width, height = (H, W) if portrait else (W, H)
    return {
        "version": 1, "width": width, "height": height, "duration": DURATION, "seed": 144,
        "frameRate": {"numerator": fps, "denominator": 1}, "automationIntensity": .8,
        "signals": [{"id": name, "stem": stem, "stemID": stem, "feature": feat,
                     "values": [{"time": t, "value": v} for t, v in points]}
                    for name, (stem, feat, points) in signals.items()],
        "layers": [
            {"kind": "image", "asset": "Artwork.png", "ambient": True, "lightColor": [.15, .55, .91],
             "values": {"contrast": .12, "saturation": .14, "vignette": .2},
             "curves": {"hue": [{"time": 0, "value": 0}, {"time": 1_300_000, "value": .62}]},
             "routes": [route("drum", "scale", .16, automated=True), route("bass", "distortion", 1.2),
                        route("anticipation", "light", .42), route("drum", "rotation", .055),
                        route("bass", "saturation", .25, "multiply")]},
            {"kind": "particles", "color": [.4, .8, 1, .6], "values": {"fall": .6, "emission": .31},
             "routes": [route("drum", "emission", .4)]},
            {"kind": "visor", "asset": "Visor.ass", "routes": [route("bass", "glow", .7)]},
            {"kind": "text", "asset": "Sung.ass", "routes": [route("anticipation", "glow", .4)]},
        ],
        "cues": [
            {"word": 0, "text": "écho", "offset": 0, "length": 2, "start": 140_000, "end": 340_000},
            {"word": 1, "text": "żółć", "offset": 0, "length": 4, "start": 340_000, "end": 600_000},
            {"word": 2, "text": "écho", "offset": 0, "length": 3, "start": 600_000, "end": 830_000},
        ],
    }


def write(path, doc):
    path.write_text(json.dumps(doc, ensure_ascii=False), encoding="utf-8")
    return path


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
