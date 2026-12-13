#!/usr/bin/env python3
"""Compare cached research IPA posteriors with native ONNX on the same recordings."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from time import perf_counter

import numpy as np

from benchmark_phonetics import export_evidence, load_ipa_model, read_pcm


def read(path):
    return json.loads(path.read_bytes())


def run(command, measured=False):
    prefix = ["/usr/bin/time", "-l"] if measured else []
    start = perf_counter()
    result = subprocess.run([*prefix, *command], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr)
    peak = re.search(r"^\s*(\d+)\s+maximum resident set size", result.stderr, re.MULTILINE)
    return {"seconds": perf_counter() - start, "peakRSSBytes": int(peak[1]) if peak else None}


def compare_posteriors(reference, trial):
    for key in ("sampleRate", "firstFrameSample", "frameHop", "labels", "blankIndex"):
        if reference[key] != trial[key]:
            raise ValueError(f"Native and research timebase or vocabulary differ at {key}.")
    n = len(reference["labels"])
    a = np.asarray(reference["logProbabilities"], np.float32).reshape(-1, n)
    b = np.asarray(trial["logProbabilities"], np.float32).reshape(-1, n)
    delta = trial["sampleCount"] - reference["sampleCount"]
    if abs(delta) > 2 or len(a) != len(b):
        raise ValueError(f"Native and research sample count differ by {delta} with {len(a)} and {len(b)} frames.")
    blank = reference["blankIndex"]
    a_probs, b_probs = np.exp(a), np.exp(b)
    absolute = abs(a_probs - b_probs)
    different = a.argmax(axis=1) != b.argmax(axis=1)
    handoff = round(12 * reference["sampleRate"] / reference["frameHop"])
    bins = np.arange(len(a)) % handoff
    windows = (bins < 10) | (bins >= handoff - 10)
    speech = (a.argmax(axis=1) != blank) | (b.argmax(axis=1) != blank)
    return {"frames": len(a), "decodedSampleCountDelta": delta, "topLabelDisagreements": int(different.sum()),
            "nonblankFrames": int(speech.sum()), "nonblankLabelDisagreements": int(different[speech].sum()),
            "handoffNeighbourFrames": int(windows.sum()), "handoffDisagreements": int(different[windows].sum()),
            "meanTotalVariation": float(absolute.sum(axis=1).mean() / 2),
            "p95BlankAbsoluteDifference": float(np.percentile(absolute[:, blank], 95)),
            "maxBlankAbsoluteDifference": float(absolute[:, blank].max())}


def timings(report, level):
    words = [word for line in report["lines"] for word in line["words"]]
    syllables = [s for word in words for s in word["syllables"]]
    if level == "phone":
        return {p["id"]: p["span"] for s in syllables for p in s["phones"] if "span" in p}
    if level == "syllable":
        groups = {s["id"]: [p["span"] for p in s["phones"] if "span" in p] for s in syllables}
    else:
        groups = {w["id"]: [p["span"] for s in w["syllables"] for p in s["phones"] if "span" in p] for w in words}
    return {key: {"start": min(s["start"] for s in spans), "end": max(s["end"] for s in spans)}
            for key, spans in groups.items() if spans}


def compare_reports(reference, trial):
    result = {}
    for level in ("phone", "syllable", "word", "hybrid"):
        if level == "hybrid":
            a, b = [{w["id"]: w["accepted"]["span"] for w in r["performance"]["words"] if "accepted" in w}
                    for r in (reference, trial)]
        else:
            a, b = (timings(r, level) for r in (reference, trial))
        shared = a.keys() & b.keys()
        differences = np.array([[abs(a[i][edge] - b[i][edge]) for edge in ("start", "end")] for i in shared])
        result[level] = {"researchPlaced": len(a), "nativePlaced": len(b), "shared": len(shared),
                         "exact": sum(a[i] == b[i] for i in shared),
                         "p95OnsetOffsetDeltaMs": (np.percentile(differences, 95, axis=0) * 1000 / reference["sampleRate"]).tolist()
                         if len(shared) else None}
    return result


def align(args, case, evidence, out):
    command = [args.binary, "align", "--mode", "hybrid", "--evidence", evidence,
               "--lyrics", case / "expected.txt", "--overrides", case / "pronunciations.json", "--output", out]
    anchors = case / "ranged-anchors.json"
    if anchors.is_file():
        command.extend(("--anchors", anchors))
    run(command)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("binary", "model", "vocab", "output"):
        parser.add_argument(f"--{key}", type=Path, required=True)
    parser.add_argument("--silence", type=Path)
    parser.add_argument("case", nargs="+", type=Path)
    args = parser.parse_args()
    args.output.mkdir()
    model, labels = None, None
    values = {}
    for case in [*args.case, *([args.silence] if args.silence else [])]:
        silence = case == args.silence
        context = {"name": "silence", "audio": str(case)} if silence else read(case / "context.json")
        name = context.get("name", case.parent.name)
        audio = Path(context["audio"])
        directory = args.output / name
        directory.mkdir()
        source = directory / "native-evidence.json"
        performance = run([args.binary, "infer", "--audio", audio, "--model", args.model,
                           "--onnx-vocab", args.vocab, "--cache", args.output / "cache", "--output", source], measured=True)
        reference = directory / "research-evidence.json" if silence else case / "evidence.json"
        if silence:
            model, labels = load_ipa_model(args.model, args.vocab)
            export_evidence(model, labels, read_pcm(audio), reference, exclusive=True)
        values[name] = {"inference": performance, "posteriors": compare_posteriors(read(reference), read(source))}
        if not silence:
            native, research = (directory / f"{backend}-alignment.json" for backend in ("native", "research"))
            align(args, case, source, native)
            align(args, case, reference, research)
            values[name]["boundaries"] = compare_reports(read(research), read(native))
        print(f"{name}: complete", file=sys.stderr, flush=True)
    print(json.dumps(values, indent=2))


if __name__ == "__main__":
    main()
