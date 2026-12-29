"""Everything in a folder with letters that many computers do not have in their alphabet, as for a user called Łukasz.

    python scripts/odd_paths_check.py TOOLS ONNXRUNTIME --work DIR [--speech]

TOOLS holds `protoke` and `protokealign`. The programs, the ONNX library, the downloaded model, the sound and the result
are all put into such a folder, and the answer has to be the one a plain folder gives. A model already in DIR is used
again, else it is downloaded: 318 MB for the phonemes, with --speech 2.5 GB more.
"""
import argparse
import json
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import wave

ODD = "Łukasz żółć 音楽"
PLACES = {"win32": "lib/onnxruntime.dll", "darwin": "Frameworks/libonnxruntime.dylib"}


def sound():
    """Four seconds of a voice made from equations: two vowels with breath between them."""
    seed, samples = 1, []
    for i in range(64_000):
        t = i / 16_000
        seed = (seed * 1_103_515_245 + 12_345) & 0x7FFFFFFF
        noise = seed / 0x3FFFFFFF - 1
        formants = (700, 1200) if t < 1.8 else (300, 2300)
        voice = sum(math.sin(2 * math.pi * 130 * k * t) / (1 + min(abs(130 * k - f) for f in formants) / 80) for k in range(1, 25))
        samples.append(0.08 * noise if 1.6 < t < 2 or t < 0.2 or t > 3.8 else 0.12 * voice)
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tools", type=Path)
    parser.add_argument("library", type=Path)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--speech", action="store_true")
    args = parser.parse_args()
    suffix = ".exe" if sys.platform == "win32" else ""
    samples, answers = sound(), {}
    clean = {k: v for k, v in os.environ.items() if k != "PROTOKE_ONNX_LIBRARY"}
    odd = args.work.resolve() / ODD

    def run(*command):
        done = subprocess.run([str(c) for c in command], env=clean, capture_output=True)
        if done.returncode:
            raise SystemExit(f"{command[0].name} {command[1]} failed: {(done.stdout + done.stderr).decode('utf-8', 'replace')[-900:]}")
        return done.stdout

    def model(tool, name):
        run(tool, "models", "install", "--root", odd / "models", name)
        row, = json.loads(run(tool, "models", "verify", "--root", odd / "models", name))["models"]
        print(f"ok   {name}: {row['state']}")
        return Path(row["folder"])

    for name, place in (("plain", args.work.resolve() / "plain"), ("odd", odd)):
        app = place / "Protoke" / "App"
        app.mkdir(parents=True, exist_ok=True)
        for part in args.tools.iterdir():
            if part.is_file():
                shutil.copy2(part, app)
        library = app.parent / PLACES.get(sys.platform, "lib/libonnxruntime.so")
        library.parent.mkdir(exist_ok=True)
        shutil.copy2(args.library, library)
        with wave.open(str(place / "song.wav"), "wb") as out:
            out.setparams((1, 2, 16_000, 0, "NONE", ""))
            out.writeframes(struct.pack(f"<{len(samples)}h", *(round(32_767 * max(-1, min(1, s))) for s in samples)))
        (place / "song.f32").write_bytes(struct.pack(f"<{len(samples)}f", *samples))
        tool, align = app / f"protoke{suffix}", app / f"protokealign{suffix}"
        assert json.loads(run(tool, "runtime"))["found"], "The program does not find its ONNX library."

        # The plain folder reads a plain copy of the same model.
        def folder(which, here=name, tool=tool, place=place):
            found = model(tool, which)
            if here == "odd":
                return found
            copy = place / which
            if not copy.exists():
                shutil.copytree(found, copy)
            return copy

        phonemes = folder("ipa")
        result = place / "heard.json"
        result.unlink(missing_ok=True)
        run(align, "infer", "--audio", place / "song.wav", "--model", phonemes / "onnx/model_quantized.onnx", "--onnx-vocab", phonemes / "vocab.json", "--output", result)
        heard = json.loads(result.read_text(encoding="utf-8"))
        labels, frames = len(heard["labels"]), len(heard["logProbabilities"]) // len(heard["labels"])
        best = {heard["labels"][max(range(labels), key=lambda k: heard["logProbabilities"][f * labels + k])] for f in range(frames)}
        assert labels == 391 and frames == 200 and len(best) > 1, (labels, frames, best)
        answers[name] = [result.read_bytes()]
        print(f"ok   {name}: phonemes heard, {sorted(best)}")
        if args.speech:
            speech = folder("parakeet-onnx")
            answers[name].append(run(tool, "recognise", "--model", speech, place / "song.f32"))
            json.loads(answers[name][-1])
            print(f"ok   {name}: speech model runs")
    if answers["plain"] != answers["odd"]:
        raise SystemExit("The two folders give different answers.")
    print("ok   the same answers from both folders")


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    main()
