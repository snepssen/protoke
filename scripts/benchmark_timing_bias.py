#!/usr/bin/env python3
"""Fit static compensation on development songs and score separate songs."""
import argparse
import json
from pathlib import Path
from statistics import median

from benchmark_protoke_projects import measure, summarize
from benchmark_timing_enhancement import asr_ranges, read, timeline, workload


def load(case, reports):
    source = read(case / "context.json")
    name = source.get("name", case.parent.name)
    report = read(reports / name / "duration.json")
    asr = asr_ranges(case, source["groups"], report["sampleRate"])
    enhanced = timeline(report, source["groups"], "overlay")
    by_id = {word["id"]: word for word in report["enhancement"]["words"]}
    origin = {
        key: (by_id[ids[0]].get("onset", {}).get("provenance"), by_id[ids[-1]].get("offset", {}).get("provenance"))
        for key, ids in source["groups"].items() if ids and all(i in by_id for i in ids)
    }
    return name, source["reference"], asr, enhanced, origin, report["sampleCount"] / report["sampleRate"]


def fit(development):
    paired = [tuple(old[k] - ref[key][k] for k in (0, 1))
              for _, ref, asr, _, _, _ in development for key, old in asr.items() if key in ref]
    if not paired:
        raise ValueError("The development partition has no timed reference words.")
    return median(v for pair in paired for v in pair), tuple(median(edge) for edge in zip(*paired))


def compensate(positions, amount, origin, duration, combined=False):
    ordered = sorted(positions, key=positions.__getitem__)
    locked = {"manuallyVerified", "manuallyLocked"}
    wishes = {}
    for key in ordered:
        causes = origin.get(key, (None, None))
        old = positions[key]
        wishes[key] = [old[i] - amount[i] if causes[i] not in locked and
                       (not combined or causes[i] in ("preservedASR", "originalASR")) else old[i] for i in (0, 1)]
    previous = 0.0
    result = {}
    for i, key in enumerate(ordered):
        start, end = positions[key]
        min_span = min(0.06, end - start)
        next_start = duration
        if i + 1 < len(ordered):
            following = ordered[i + 1]
            next_start = max(wishes[following][0], positions[following][0])
        first = max(previous, min(wishes[key][0], next_start - min_span))
        last = min(next_start, max(first + min_span, wishes[key][1]))
        if last - first < min_span - 1e-8 or any(value in locked for value in origin.get(key, ())):
            first, last = start, end
        if first < previous - 1e-8:
            # Keep the entire source unchanged if this policy would cross
            # a protected placement or worsen an existing ordering problem.
            return positions
        result[key] = (first, last)
        previous = last
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--development", nargs="+", required=True, type=Path)
    parser.add_argument("--evaluation", nargs="+", required=True, type=Path)
    parser.add_argument("--reports", required=True, type=Path)
    args = parser.parse_args()
    development = [load(path, args.reports) for path in args.development]
    evaluation = [load(path, args.reports) for path in args.evaluation]
    if {r[0] for r in development} & {r[0] for r in evaluation}:
        parser.error("Use separate development and evaluation songs.")
    global_shift, edges = fit(development)
    base, refs = {}, {}
    configs = {mode: {} for mode in ("asr", "global", "separateEdges", "acoustic", "combined")}
    for name, reference, asr, acoustic, origin, duration in evaluation:
        refs.update({(name, key): span for key, span in reference.items()})
        base.update({(name, key): span for key, span in asr.items()})
        entries = [asr, compensate(asr, (global_shift, global_shift), origin, duration),
                   compensate(asr, edges, origin, duration), acoustic,
                   compensate(acoustic, edges, origin, duration, combined=True)]
        for collection, entries in zip(configs.values(), entries):
            collection.update({(name, key): span for key, span in entries.items()})
    result = {mode: {"workload": workload(refs, base, candidate, set()),
                     "boundaries": summarize(measure(refs, candidate), len(refs))}
              for mode, candidate in configs.items()}
    print(json.dumps({"development": [d[0] for d in development],
                      "evaluation": [e[0] for e in evaluation],
                      "fitSeconds": {"global": global_shift, "onset": edges[0], "offset": edges[1]},
                      "reference": "selected manual-correction song references", "results": result}, indent=2))


if __name__ == "__main__":
    main()
