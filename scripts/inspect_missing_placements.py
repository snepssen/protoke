#!/usr/bin/env python3
"""Classify missing-ASR problems after decoding, using retained candidates and manual references."""
import argparse
from collections import Counter
import json
from pathlib import Path

from benchmark_protoke_projects import predicted_ranges


def read(path):
    return json.loads(path.read_bytes())


def inspect(case, current, previous, tolerance):
    context = read(case/"context.json")
    original = read(case/"ranged-anchors.json")
    global_placements = predicted_ranges(read(case/"anchored.json"), context["groups"])
    groups = context["groups"]
    report, before = (read(folder/"duration.json") for folder in (current, previous))
    rate = report["sampleRate"]
    pass4 = {word["id"]: word for word in before["performance"]["words"]}
    pass5 = {word["id"]: word for word in report["performance"]["words"]}
    accepted = {word["id"]: word for word in report["enhancement"]["words"]}
    output = []
    for i, truth in context["reference"].items():
        ids = groups.get(i)
        if not ids or ids[0] in original:
            continue
        if len(ids) != 1:
            output.append({"index": int(i), "classification": "multiTokenNotScored", "sourceWordIDs": ids})
            continue
        identifier = ids[0]
        word = pass5[identifier]
        good = lambda error: abs(error) <= tolerance
        def annotate(candidates):
            return [{**c, "onsetErrorMs": (c["span"]["start"]/rate - truth[0])*1000,
                     "offsetErrorMs": (c["span"]["end"]/rate - truth[1])*1000} for c in candidates]
        before_candidates, candidates = annotate(pass4[identifier]["candidates"]), annotate(word["candidates"])
        oracle = any(good(c["onsetErrorMs"]) and good(c["offsetErrorMs"]) for c in candidates)
        prior_oracle = any(good(c["onsetErrorMs"]) and good(c["offsetErrorMs"]) for c in before_candidates)
        onset = any(good(c["onsetErrorMs"]) for c in candidates)
        offset = any(good(c["offsetErrorMs"]) for c in candidates)
        selected = accepted[identifier]
        placed = "onset" in selected and "offset" in selected
        placed_correct = placed and good((selected["onset"]["sample"]/rate-truth[0])*1000) and good((selected["offset"]["sample"]/rate-truth[1])*1000)
        classification = ("placedCorrectly" if placed_correct else "wrongAcceptedPlacement" if placed else
                          "correctRangeStillUnselected" if oracle else "onlyOneBoundaryWithinTolerance" if onset or offset else
                          "candidatesAtOtherTimes" if candidates else "noCandidateRetained")
        legacy = global_placements.get(i)
        output.append({"index": int(i), "sourceWordIDs": ids, "referenceSeconds": truth, "classification": classification,
                       "fifthPassOracle": oracle,"fourthPassOracle": prior_oracle, "onsetOracle": onset, "offsetOracle": offset,
                       "oldHintedDecoderRange": legacy, "oldHintedOnsetWithinTolerance":
                           legacy is not None and good((legacy[0]-truth[0])*1000),
                       "incompleteRecognition": selected["incompleteRecognition"], "status":word["status"],
                       "reasons":word["reasons"], "searchWindow":word.get("window"), "previous":before_candidates,"current":candidates})
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--current", type=Path, required=True)
    parser.add_argument("--previous", type=Path, required=True)
    parser.add_argument("--tolerance-ms", type=float, default=100)
    parser.add_argument("case", nargs="+", type=Path)
    args = parser.parse_args()
    songs = {case.parent.name: inspect(case, args.current/case.parent.name, args.previous/case.parent.name,
                                     args.tolerance_ms) for case in args.case}
    rows = [r for song in songs.values() for r in song]
    print(json.dumps({"toleranceMs":args.tolerance_ms,"missingASR":len(rows),
                      "summary":dict(Counter(r["classification"] for r in rows)),
                      "oracle":{key:sum(r.get(key,False) for r in rows) for key in
                                ("fifthPassOracle","fourthPassOracle","onsetOracle","offsetOracle","oldHintedOnsetWithinTolerance")},
                      "perSong":songs},ensure_ascii=False,indent=2))


if __name__ == "__main__":
    main()
