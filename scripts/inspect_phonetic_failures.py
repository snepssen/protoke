#!/usr/bin/env python3
"""Trace already-decoded song failures without feeding manual timings into alignment."""
import argparse
import json
from pathlib import Path

import numpy as np


def read(path):
    return json.loads(path.read_text())


def trace(folder, cutoff):
    alignment = read(folder / "anchored.json")
    context = read(folder / "context.json")
    errors = read(folder / "errors.json")["methods"]["anchored"]
    anchors = read(folder / "anchors.json")
    audio = read(folder / "evidence.json")
    rate = alignment["sampleRate"]
    labels = audio["labels"]
    vocabulary = {label: index for index, label in enumerate(labels)}
    blank = audio["blankIndex"]
    hop, phase = audio["frameHop"], audio["firstFrameSample"]
    matrix = np.asarray(audio["logProbabilities"], dtype=np.float32).reshape(-1, len(labels))
    source = [word for line in alignment["lyrics"]["lines"] for word in line["words"]]
    aligned = {word["id"]: word for line in alignment["lines"] for word in line["words"]}
    text = {f"{word['range']['start']}:{word['range']['length']}": word["text"] for word in source}
    pronunciations = {item["wordID"]: item["variants"] for item in alignment["pronunciations"]}
    groups = context["groups"]
    ordered = list(groups)
    line_words = [[word["text"].casefold() for word in line["words"]] for line in alignment["lyrics"]["lines"]]
    repeated = {}
    flattened = [word for line in line_words for word in line]
    for i, key in enumerate(text):
        phrase = tuple(flattened[i:i + 3])
        repeated[key] = sum(tuple(flattened[j:j + 3]) == phrase
                            for j in range(len(flattened) - 2)) if len(phrase) == 3 else 0

    def frame_range(sample, radius):
        centre = int((sample - phase) / hop)
        return range(max(0, centre - radius), min(len(matrix), centre + radius + 1))

    def local(sample):
        return [{"sample": phase + i * hop,
                 "top": {labels[j]: round(float(matrix[i, j]), 3)
                         for j in np.argsort(matrix[i])[-3:][::-1]}}
                for i in frame_range(sample, 5)]

    def describe(index):
        ids = groups[index]
        phones = [p for key in ids for s in aligned[key]["syllables"] for p in s["phones"]]
        spans = [p["span"] for p in phones if p.get("span")]
        lo = min((s["start"] for s in spans), default=None)
        hi = max((s["end"] for s in spans), default=None)
        return {"sourceWordIndex": int(index), "text": " ".join(text[key] for key in ids),
                "predictedSamples": [lo, hi] if lo is not None else None,
                "archivedASRSeconds": context["archived"].get(index),
                "softAnchor": anchors.get(ids[0]), "pathPhones": phones,
                "review": sorted({r for key in ids for r in aligned[key]["review"]})}

    result = []
    for index in ordered:
        if index not in errors or max(map(abs, errors[index])) < cutoff:
            continue
        row = describe(index)
        reference = context["reference"][index]
        sample = row["predictedSamples"][0]
        anchor = row["softAnchor"]
        bonus = anchor["weight"] * max(0, 1 - abs(sample - anchor["sample"]) / rate) if anchor else 0
        # Search for locally strong first-phone evidence outside the selected location.
        # These peaks are diagnostic observations and do not claim a matching word.
        expected = [p["expected"]["symbol"] for p in row["pathPhones"]]
        first = next((vocabulary[p] for p in expected if p in vocabulary and vocabulary[p] != blank), None)
        peaks = []
        if first is not None:
            label_score = matrix[:, first]
            for i in np.argsort(label_score)[::-1]:
                if label_score[i] < -2:
                    break
                position = int(i) * hop + phase
                if all(abs(position - item["sample"]) >= rate / 3 for item in peaks):
                    peaks.append({"sample": position, "logPosterior": round(float(label_score[i]), 3)})
                if len(peaks) == 5:
                    break
        position = ordered.index(index)
        row.update({
            "referenceSeconds": reference, "onsetOffsetErrorMs": errors[index],
            "expectedDurationSamples": round((reference[1] - reference[0]) * rate),
            "predictedDurationSamples": row["predictedSamples"][1] - sample,
            "left": describe(ordered[position - 1]) if position else None,
            "right": describe(ordered[position + 1]) if position + 1 < len(ordered) else None,
            "pronunciationsInDecoderOrder": {key: pronunciations[key] for key in groups[index]},
            "chosenPronunciationIndex": 0,
            "phoneDeletions": [p["expected"]["symbol"] for p in row["pathPhones"] if not p.get("span")],
            "anchorBonusAtWordOnsetUpperBound": bonus,
            "firstPhonePeaks": peaks,
            "posteriorAtPrediction": local(sample),
            "posteriorAtReference": local(round(reference[0] * rate)),
            "posteriorAtASR": local(anchor["sample"]) if anchor else [],
            "followingThreeWordPhraseCount": repeated[groups[index][0]],
            "unassignedNearPredictionOrReference": [item for item in alignment["unassigned"]
                if min(abs(item["span"]["start"] - sample),
                       abs(item["span"]["start"] - round(reference[0] * rate))) <= rate],
        })
        result.append(row)
    return {"song": folder.parent.name, "sampleRate": rate, "frameHop": hop,
            "thresholdMs": cutoff, "appliesTo": "onsetOrOffset",
            "decoder": {"phoneSkipCost": 5, "unexplainedFrameCostFloor": -2.25,
                        "anchorRadiusSeconds": 1, "durationModel": "per-frame emission"},
            "failures": result}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--threshold-ms", type=float, default=500)
    parser.add_argument("case", nargs="+", type=Path)
    args = parser.parse_args()
    print(json.dumps([trace(case, args.threshold_ms) for case in args.case], ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
