"""Compare native MLX recognition with the Python MLX engine on real songs.

    python scripts/mlx_oracle.py record --out FOLDER SONG...
    python scripts/mlx_oracle.py compare --tool protokehear --out FOLDER [--summary FILE]

`record` runs `transcribe.mlx_parakeet`, the engine the app has used, and keeps
its samples, the tokens of every section, the joined tokens and the final words.
`compare` gives the same samples to `protokehear recognise`. Each engine
gets its own process per song, so time and memory include loading the model.
"""
import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STEP = 52.0  # a section starts every 60 - 8 seconds
sys.path[:0] = [str(ROOT)]


def measured(command, **options):
    """Run a command: its result, seconds and peak memory in bytes."""
    began = time.perf_counter()
    run = subprocess.run(["/usr/bin/time", "-l", *command], capture_output=True, **options)
    seconds = time.perf_counter() - began
    text = run.stderr.decode(errors="replace")
    peak = re.search(r"(\d+)\s+peak memory footprint", text)
    if run.returncode:
        raise SystemExit(f"{command}: {run.stdout.decode()[-400:]} {text[-1200:]}")
    return run.stdout, round(seconds, 2), int(peak.group(1)) if peak else None


def token(value):
    return [value.id, value.start, value.duration, value.confidence]


def record_one(song, out):
    import mlx.core as mx
    import numpy as np
    from parakeet_mlx import parakeet
    from transcribe.mlx_parakeet import MlxParakeetEngine
    import platform_support

    sections, kept = [], {}
    load, mel = parakeet.load_audio, parakeet.get_logmel
    generate = parakeet.ParakeetTDT.generate

    def load_audio(*args, **options):
        samples = load(*args, **options)
        np.array(samples, dtype=np.float32).tofile(out.with_suffix(".f32"))
        return samples

    def get_logmel(samples, settings):
        result = mel(samples, settings)
        kept.setdefault("mel", np.array(result.astype(mx.float32)))
        return result

    def generated(self, features, **options):
        if "encoded" not in kept:
            kept["encoded"] = np.array(self.encoder(features)[0].astype(mx.float32))
        result = generate(self, features, **options)
        sections.append([token(t) for t in result[0].tokens])
        return result

    joined = []
    split = parakeet.tokens_to_sentences

    def to_sentences(tokens, config):
        joined[:] = [token(t) for t in tokens]
        return split(tokens, config)

    parakeet.load_audio, parakeet.get_logmel = load_audio, get_logmel
    parakeet.ParakeetTDT.generate, parakeet.tokens_to_sentences = generated, to_sentences
    words = MlxParakeetEngine(ffmpeg=platform_support.find_ffmpeg()).transcribe(str(song))
    np.savez(out.with_suffix(".npz"), **kept)
    out.write_text(json.dumps({"song": song.name, "mlx": mx.__version__, "sections": sections, "joined": joined, "words": words}, ensure_ascii=False))


def record(args):
    args.out.mkdir(parents=True, exist_ok=True)
    for song in args.songs:
        out = args.out / f"{song.parent.name}-{song.stem}.json"
        subprocess.run([sys.executable, __file__, "one", "--out", str(out), str(song)], check=True)
        code = ("import sys; sys.path[:0]=[sys.argv[1]]; import platform_support; from transcribe.mlx_parakeet import MlxParakeetEngine; "
                "MlxParakeetEngine(ffmpeg=platform_support.find_ffmpeg()).transcribe(sys.argv[2])")
        _, seconds, peak = measured([sys.executable, "-c", code, str(ROOT), str(song)])
        document = json.loads(out.read_text())
        document.update(seconds=seconds, peakBytes=peak)
        out.write_text(json.dumps(document, ensure_ascii=False))
        print(json.dumps({"song": out.stem, "words": len(document["words"]), "sections": len(document["sections"]),
                          "seconds": seconds, "peakMiB": round((peak or 0) / 2**20)}), flush=True)


def compare(args):
    from transcribe import hub
    from transcribe.mlx_parakeet import DEFAULT_MODEL

    folder, rows, version = hub.snapshot_dir(DEFAULT_MODEL), [], None
    for file in sorted(args.out.glob("*.f32")):
        python = json.loads(file.with_suffix(".json").read_text())
        samples = file.read_bytes()
        answer, seconds, peak = measured([args.tool, "recognise", "--model", folder, "--tokens", "-"], input=samples)
        native = json.loads(answer)
        file.with_suffix(".native").write_bytes(answer)
        version = native["runtime"]
        ids = lambda tokens: [t[:3] for t in tokens]  # noqa: E731
        # Python's sections were kept before their place in the song was added.
        placed = [[[t[0], t[1] + index * STEP, t[2]] for t in section] for index, section in enumerate(python["sections"])]
        rows.append({
            "song": file.stem, "seconds": round(len(samples) / 4 / 16000, 1), "words": len(python["words"]), "nativeWords": len(native["words"]),
            "wordsIdentical": native["words"] == python["words"],
            "textIdentical": [w["text"] for w in native["words"]] == [w["text"] for w in python["words"]],
            "joinedIdentical": ids(native["joined"]) == ids(python["joined"]),
            "sectionsIdentical": sum(ids(a) == ids(b) for a, b in zip(native["sections"], placed)),
            "sections": len(python["sections"]), "nativeSections": len(native["sections"]),
            "pythonSeconds": python["seconds"], "nativeSeconds": seconds,
            "pythonPeakMiB": round((python["peakBytes"] or 0) / 2**20), "nativePeakMiB": round((peak or 0) / 2**20)})
        print(json.dumps(rows[-1]), flush=True)
    summary = {"nativeRuntime": version, "songs": rows, "identical": sum(r["wordsIdentical"] for r in rows)}
    (args.summary or args.out / "summary.json").write_text(json.dumps(summary, indent=1))
    print(f"{summary['identical']} of {len(rows)} songs identical")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("record", "one"):
        command = commands.add_parser(name)
        command.add_argument("--out", required=True, type=Path)
        command.add_argument("songs", nargs="+", type=Path)
    command = commands.add_parser("compare")
    command.add_argument("--tool", required=True)
    command.add_argument("--out", required=True, type=Path)
    command.add_argument("--summary", type=Path)
    args = parser.parse_args()
    if args.command == "one":
        record_one(args.songs[0], args.out)
    else:
        (record if args.command == "record" else compare)(args)


if __name__ == "__main__":
    main()
