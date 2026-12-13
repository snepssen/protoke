"""Public composition and original synthetic audio for local diagnostics."""
from __future__ import annotations

import json
import math
from pathlib import Path
import struct
import wave
import zlib

W, H = 320, 180
DURATION = 2_000_000


def png(path, width, height, *, fill=None):
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            colour = fill if fill is not None else (45 + x % 137, 45 + y % 105, 65 + (x // 13 * 23 + y // 11 * 7) % 147)
            rows.extend(colour)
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



def author(root):
    root = Path(root)
    recipe = write(root / "composition.json", fixture(root))
    with wave.open(str(root / "Synthetic.wav"), "wb") as stream:
        stream.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
        stream.writeframes(b"".join(struct.pack("<h", round(8000 * math.sin(2 * math.pi * 220 * i / 24000)))
                                    for i in range(48000)))
    return recipe


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    print(author(parser.parse_args().directory))


def run(cli, backend, ffmpeg, ffprobe):
    """Use only generated assets. Return fixed stage names and results."""
    import subprocess
    import tempfile
    import time

    stages = {"initialise": "unavailable", "preview": "unavailable", "seek": "unavailable",
              "textureTextVisorAndModulation": "unavailable", "encodeAndMux": "unavailable",
              "cancel": "unavailable"}
    if not cli:
        return stages
    with tempfile.TemporaryDirectory(prefix="protoke-qualification-") as directory:
        root = Path(directory)
        scene = author(root)
        try:
            status = subprocess.run([cli, "--probe-json"], capture_output=True, check=True, timeout=16)
            if not json.loads(status.stdout).get("ready"):
                return stages
            stages["initialise"] = "passed"
            width, height = W, H
            clocks = [310_000, 900_000, 310_000]
            frames = []
            if backend == "webgpu":
                commands = [{"op": "frame", "id": i, "time": t} for i, t in enumerate(clocks)]
                out = subprocess.run([cli, scene, "--preview-session"], check=True,
                    input=("".join(json.dumps(command) + "\n" for command in commands)).encode(),
                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=30).stdout
                offset = 0
                for i, clock in enumerate(clocks):
                    end = out.index(b"\n", offset)
                    header = json.loads(out[offset:end])
                    offset = end + 1
                    if header["id"] != i or header["time"] != clock or header["bytes"] != width * height * 4:
                        raise ValueError("Unexpected frame header.")
                    frames.append(out[offset:offset + header["bytes"]])
                    offset += header["bytes"]
            else:
                raw = subprocess.check_output([cli, scene, "--output", "-"], stderr=subprocess.DEVNULL, timeout=25)
                size = width * height * 4
                frames = [raw[i * size:(i + 1) * size] for i in (18, 54)]
            stages["preview"] = "passed" if all(len(frame) == width * height * 4 for frame in frames) else "failed"
            if backend == "webgpu":
                stages["seek"] = "passed" if frames[0] == frames[2] else "failed"
            stages["textureTextVisorAndModulation"] = "passed" if frames[0] != frames[1] and any(frames[0]) else "failed"
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            stages["preview"] = "failed"
        if ffmpeg and ffprobe:
            try:
                encoded = root / "proof.mp4"
                flags = ["--output", "-"]
                expected_count = "120"
                if backend == "webgpu":
                    flags += ["--frames", "24"]
                    expected_count = "24"
                with subprocess.Popen([cli, scene, *flags], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as source:
                    try:
                        subprocess.run([ffmpeg, "-v", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", f"{W}x{H}",
                                        "-r", "60", "-i", "pipe:0", "-i", root / "Synthetic.wav", "-shortest",
                                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", encoded],
                                       stdin=source.stdout, check=True, capture_output=True, timeout=30)
                        if source.wait(timeout=5) != 0:
                            raise ValueError("Renderer failed.")
                    finally:
                        source.stdout.close()
                        if source.poll() is None:
                            source.kill()
                            source.wait()
                probe = subprocess.check_output([ffprobe, "-v", "error", "-show_entries",
                                                 "stream=codec_type,nb_frames", "-of", "json", encoded], timeout=10)
                streams = json.loads(probe)["streams"]
                expected = any(s.get("codec_type") == "video" and s.get("nb_frames") == expected_count for s in streams)
                stages["encodeAndMux"] = "passed" if expected and any(
                    s.get("codec_type") == "audio" for s in streams) else "failed"
            except (OSError, ValueError, KeyError, subprocess.SubprocessError):
                stages["encodeAndMux"] = "failed"
                if "source" in locals() and source.poll() is None:
                    source.kill()
                    source.wait()
        try:
            # Leave stdout unread so the renderer cannot finish all the frames.
            with subprocess.Popen([cli, scene, "--output", "-"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
                time.sleep(.25)
                try:
                    child.terminate()
                    child.stdout.close()
                    child.wait(timeout=5)
                    stages["cancel"] = "passed" if child.returncode != 0 else "failed"
                finally:
                    if child.poll() is None:
                        child.kill()
                        child.wait()
        except (OSError, subprocess.SubprocessError):
            stages["cancel"] = "failed"
            if "child" in locals() and child.poll() is None:
                child.kill()
                child.wait()
    return stages
