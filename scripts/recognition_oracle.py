"""Compare native Parakeet recognition with the Python engine on real songs.

    python scripts/recognition_oracle.py --tool protoke --library libonnxruntime.dylib --out FOLDER SONG...

Both get the same FFmpeg samples and model. Writes one JSON per song with both
word lists, and `summary.json`. Songs run one at a time: the model takes more
than 2 GB in each process.
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT)]

import platform_support  # noqa: E402
from transcribe import audio, hub, onnx_parakeet  # noqa: E402


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tool", required=True)
    parser.add_argument("--library", required=True)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("songs", nargs="+", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    ffmpeg = platform_support.find_ffmpeg()
    folder = hub.snapshot_dir(onnx_parakeet._repo(onnx_parakeet.DEFAULT_MODEL))
    engine = onnx_parakeet.OnnxParakeetEngine(ffmpeg=ffmpeg, model_path=folder)
    engine._load()
    rows = []
    for song in args.songs:
        samples = audio.decode_mono(str(song), ffmpeg)
        began = time.perf_counter()
        python = []
        for offset, chunk in audio.chunks(samples):
            result = engine._model.recognize(audio.to_numpy(chunk), sample_rate=audio.SAMPLE_RATE)
            python += onnx_parakeet._words_from_result(result, offset, len(chunk) / audio.SAMPLE_RATE)
        middle = time.perf_counter()
        run = subprocess.run([args.tool, "recognise", "--model", folder, "--library", args.library, "-"],
                             input=samples.tobytes(), capture_output=True)
        ended = time.perf_counter()
        if run.returncode:
            raise SystemExit(f"{song.name}: {run.stdout.decode()} {run.stderr.decode()[-400:]}")
        native = json.loads(run.stdout)
        same = native["words"] == python
        rows.append({"song": song.name, "seconds": round(len(samples) / audio.SAMPLE_RATE, 1), "words": len(python),
                     "nativeWords": len(native["words"]), "identical": same,
                     "differing": sum(a != b for a, b in zip(python, native["words"])) + abs(len(python) - len(native["words"])),
                     "pythonSeconds": round(middle - began, 1), "nativeSecondsWithLoading": round(ended - middle, 1)})
        print(json.dumps(rows[-1]), flush=True)
        (args.out / f"{song.parent.name}-{song.stem}.json").write_text(json.dumps({"python": python, "native": native["words"]}, ensure_ascii=False))
    (args.out / "summary.json").write_text(json.dumps({"runtime": native["runtime"], "songs": rows}, indent=1))


if __name__ == "__main__":
    main()
