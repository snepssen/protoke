#!/usr/bin/env python3
"""Prepare decoded evidence for occurrence-aware Voice Forge fixture benchmarks."""
import argparse
import json
import os
from pathlib import Path
import tempfile

from benchmark_phonetics import RATE, dump, export_evidence, load_ipa_model, read_pcm
from benchmark_protoke_projects import baseline_ranges, prepare_lyrics, words
import lyrics_align
import transcribe


def prepare(folder, output, binary, espeak, model, inventory):
    text = (folder / "source.txt").read_text()
    recipe = json.loads((folder / "transform.json").read_text())
    audio = folder / "fixture.wav"
    pcm = read_pcm(audio)
    def clock(value):
        return round(value * RATE / recipe["sampleRate"])
    if abs(clock(recipe["sampleCount"]) - len(pcm)) > 1:
        raise ValueError(f"{folder.name}: incompatible fixture audio and annotation.")
    output.mkdir()
    with tempfile.TemporaryDirectory(prefix="protoke-fixture-source-") as local:
        scratch = Path(local)
        groups = prepare_lyrics(binary, text.splitlines(), [{"text": t} for t in text.split()], scratch, espeak)
        for name in ("expected.txt", "pronunciations.json"):
            (output / name).write_bytes((scratch / name).read_bytes())
    annotation = []
    for i, event in enumerate(recipe["events"]):
        annotation.append({"id": f"fixture:{i}", "span": {"start": clock(event["start"]), "end": min(len(pcm), clock(event["end"]))},
                           "kind": event["kind"], "unit": event["unit"],
                           "sourceWordIDs": [word for index in event["sourceIndices"] for word in groups[index]],
                           **({"text": event["text"]} if "text" in event else {}),
                           "boundaryToleranceSamples": clock(event["toleranceSamples"])})
    dump(output / "annotation.json", {"sampleRate": RATE, "sampleCount": len(pcm), "events": annotation,
                                      "omittedSourceWordIDs": [word for index in recipe["omittedIndices"] for word in groups[index]]})
    dump(output / "context.json", {"audio": str(audio.resolve()), "name": folder.name})
    observed = transcribe.transcribe(str(audio), ffmpeg="ffmpeg")
    observed_clock = [{"text": word["text"],
                       "span": {"start": round(word["start"] * RATE), "end": round(word["end"] * RATE)}} for word in observed]
    dump(output / "asr-words.json", [word for word in observed_clock
                                     if 0 <= word["span"]["start"] < word["span"]["end"] <= len(pcm)])
    aligned, _ = lyrics_align.corrected_json(observed, text.splitlines())
    anchors = {}
    for i, (start, end) in baseline_ranges(words(aligned)).items():
        if i not in groups or not 0 <= start < end <= len(pcm) / RATE:
            continue
        if i == recipe["badAnchor"]:
            # Deliberately wrong ASR hint, derived from ASR instead of a label.
            shift = 11 if end + 11 < len(pcm) / RATE else -11
            start += shift
            end += shift
        perturbation = recipe.get("anchorPerturbations", {}).get(str(i), {})
        if perturbation.get("drop"):
            continue
        start += perturbation.get("onsetMs", 0) / 1000
        end += perturbation.get("offsetMs", 0) / 1000
        if 0 <= start < end <= len(pcm) / RATE:
            anchors[groups[i][0]] = {"sample": round(start * RATE), "endSample": round(end * RATE), "weight": 0.6}
    dump(output / "ranged-anchors.json", anchors)
    export_evidence(model, inventory, pcm, output / "evidence.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--espeak", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--vocab", type=Path, required=True)
    parser.add_argument("--fixtures", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir()
    os.environ["HF_HUB_OFFLINE"] = "1"
    model, inventory = load_ipa_model(args.model, args.vocab)
    for folder in sorted(args.fixtures.iterdir()):
        if (folder / "transform.json").is_file():
            prepare(folder, args.output / folder.name, args.binary.resolve(), args.espeak.resolve(), model, inventory)
            print(f"Prepared {folder.name}", flush=True)


if __name__ == "__main__":
    main()
