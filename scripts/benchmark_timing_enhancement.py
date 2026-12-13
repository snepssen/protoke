#!/usr/bin/env python3
"""Score timing overlays, review workload and occurrence ablations on cached inputs."""
import argparse
from collections import Counter
import json
from pathlib import Path
import sys

import numpy as np

from benchmark_native_ipa import run
from benchmark_performance import occurrence_scores
from benchmark_protoke_projects import measure, predicted_ranges, summarize


def read(path):
    return json.loads(path.read_bytes())


def timeline(report, groups, layer):
    if layer == "global":
        return predicted_ranges(report, groups)
    if layer == "overlay":
        rows = {w["id"]: {"start": w["onset"]["sample"], "end": w["offset"]["sample"]}
                for w in report["enhancement"]["words"] if "onset" in w and "offset" in w}
    else:
        rows = {w["id"]: w[layer]["span"] for w in report["performance"]["words"] if layer in w}
    result = {}
    for key, ids in groups.items():
        spans = [rows.get(word) for word in ids]
        if spans and all(spans):
            result[key] = (min(s["start"] for s in spans) / report["sampleRate"],
                           max(s["end"] for s in spans) / report["sampleRate"])
    return result


def asr_ranges(case, groups, rate):
    hints = read(case / "ranged-anchors.json")
    return {i: (hints[ids[0]]["sample"] / rate, hints[ids[0]]["endSample"] / rate)
            for i, ids in groups.items() if ids[0] in hints}


def workload(reference, baseline, proposed, review):
    results = {}
    for tolerance in (20, 50, 100, 200, 500):
        counts = Counter()
        interventions = []
        for key in reference.keys():
            old, new = baseline.get(key), proposed.get(key)
            target = reference[key]
            threshold = tolerance / 1000 + 1e-10
            before = [old is not None and abs(a - b) <= threshold for a, b in zip(old or target, target)]
            after = [new is not None and abs(a - b) <= threshold for a, b in zip(new or target, target)]
            counts["baselineBoundaryInterventions"] += before.count(False)
            counts["enhancedBoundaryInterventions"] += after.count(False)
            counts["baselineWordInterventions"] += not all(before)
            counts["enhancedWordInterventions"] += not all(after)
            if old and new:
                for a, b in zip(before, after):
                    counts["correctBoundariesPreserved"] += a and b
                    counts["incorrectBoundariesCorrected"] += not a and b
                    counts["correctBoundariesMadeIncorrect"] += a and not b
                if all(before) and key in review:
                    counts["originallyCorrectFlagged"] += 1
                if abs(new[0] - target[0]) > 2:
                    counts["largeInheritedOrIntroduced"] += 1
                    if abs(old[0] - target[0]) <= 2:
                        counts["newLargeOnsetErrors"] += 1
            if old is None and new is not None:
                counts["recoveredWordsCorrect"] += all(after)
                counts["recoveredWordsIncorrect"] += not all(after)
                counts["newLargeOnsetErrors"] += abs(new[0] - target[0]) > 2
            if new is None:
                counts["remainingUnresolved"] += 1
                counts["baselinePlacementsLost"] += old is not None
            elif abs(new[0] - target[0]) > 2:
                counts["possibleStructuralOnsetErrors"] += 1
            else:
                counts["onsetOnly"] += not after[0] and after[1]
                counts["offsetOnly"] += after[0] and not after[1]
                counts["bothEdgesWrong"] += not after[0] and not after[1]
            if not all(after):
                interventions.append(target)
        counts["netBoundarySavings"] = counts["baselineBoundaryInterventions"] - counts["enhancedBoundaryInterventions"]
        counts["netWordSavings"] = counts["baselineWordInterventions"] - counts["enhancedWordInterventions"]
        # A regional diagnostic counts adjacent manual targets within two seconds
        # as one investigation. This is separate from edit counts and elapsed time.
        ordered = sorted(interventions)
        counts["remainingTargetRegions"] = sum(i == 0 or current[0] - ordered[i - 1][1] > 2
                                               for i, current in enumerate(ordered))
        results[str(tolerance)] = dict(counts)
    return results


def diagnostics(report, groups, baseline, timeline, reference):
    words = report["enhancement"]["words"]
    by_id = {w["id"]: w for w in words}
    base = sorted((span[0], key) for key, span in baseline.items())
    syllable_counts = {w["wordID"]: len(w["variants"][0]["syllables"]) for w in report["pronunciations"] if w["variants"]}
    phone_counts = {w["wordID"]: sum(len(s["phones"]) for s in w["variants"][0]["syllables"])
                    for w in report["pronunciations"] if w["variants"]}
    durations = {s["id"]: s["span"]["end"] - s["span"]["start"] for w in words for s in w["syllables"]}
    phones = [p for w in words for s in w["syllables"] for p in s["phones"]]
    frames = Counter((p["span"]["end"] - p["span"]["start"]) < report["sampleRate"] * 0.041 for p in phones)
    density = {}
    times = np.array([position for position, _ in base])
    for position, key in base:
        neighbours = base[np.searchsorted(times, position - 1):np.searchsorted(times, position + 1, side="right")]
        density_bin = "under2.5WPS" if len(neighbours) < 5 else "2.5to4WPS" if len(neighbours) <= 8 else "over4WPS"
        stats = density.setdefault(density_bin, Counter())
        ids = groups[key]
        stats["words"] += 1
        stats["estimatedLocalSyllablesPerSecondTotal"] += sum(syllable_counts.get(i, 0) for _, j in neighbours for i in groups[j]) / 2
        stats["estimatedLocalPhonesPerSecondTotal"] += sum(phone_counts.get(i, 0) for _, j in neighbours for i in groups[j]) / 2
        stats["incompleteRecognition"] += any(by_id[i]["incompleteRecognition"] for i in ids)
        stats["changedOnsetOver100ms"] += key in timeline and abs(timeline[key][0] - baseline[key][0]) > 0.1
        if key in reference and key in timeline:
            stats["scoredManualWords"] += 1
            stats["within100msOnsets"] += abs(timeline[key][0] - reference[key][0]) <= 0.1
    overlaps = sum(a[1] > b[0] for a, b in zip(timeline.values(), list(timeline.values())[1:]))
    regions = report["enhancement"]["regions"]
    duration = report["sampleCount"] / report["sampleRate"]
    region_ranges = sorted((r["span"]["start"], r["span"]["end"]) for r in regions if "span" in r)
    reviewed_samples, last = 0, 0
    for start, end in region_ranges:
        reviewed_samples += max(0, end - max(last, start))
        last = max(last, end)
    return {"durationSeconds": duration, "writtenWords": len(words), "asrPlacements": len(baseline), "overlayPlacements": len(timeline),
            "wordProvenance": dict(Counter(w["onset"]["provenance"] if "onset" in w else "unresolved" for w in words)),
            "offsetProvenance": dict(Counter(w["offset"]["provenance"] if "offset" in w else "unresolved" for w in words)),
            "reviewCategories": dict(Counter(w["review"] for w in words if "review" in w)),
            "occurrences": dict(Counter(w["kind"] for w in report["performance"]["events"])),
            "overlappingWordSpansInSourceOrder": overlaps, "reviewRegions": len(regions),
            "reviewRegionsWithTime": len(region_ranges), "timedReviewSeconds": reviewed_samples / report["sampleRate"],
            "acousticallySupportedSyllables": len(durations), "syllablesMedianDurationMs":
            float(np.median(list(durations.values())) * 1000 / report["sampleRate"]) if durations else None,
            "overlayPhones": len(phones), "phonesAtMostTwo20msFrames": frames[True], "density": density}


def process(args, case):
    context = read(case / "context.json")
    name = context.get("name", case.parent.name)
    print(f"{name}: evaluating", file=sys.stderr, flush=True)
    target = args.output / name
    target.mkdir()
    annotation = read(case / "annotation.json") if (case / "annotation.json").exists() else None
    groups, reference = context.get("groups", {}), context.get("reference", {})
    if annotation:
        groups = {item["id"]: item["sourceWordIDs"] for item in annotation["events"] if item["kind"] == "matched"}
        reference = {item["id"]: [item["span"][edge] / annotation["sampleRate"] for edge in ("start", "end")]
                     for item in annotation["events"] if item["id"] in groups}
    audio = Path(context["audio"])
    waveform = ["--waveform", audio]
    align = [args.binary, "align", "--mode", "hybrid", "--evidence", case / "evidence.json", "--lyrics", case / "expected.txt",
             "--overrides", case / "pronunciations.json", "--anchors", case / "ranged-anchors.json",
             "--transcript", case / "asr-words.json", "--espeak", args.espeak]
    names = [("preserving", []), ("displacement", ["--displacement", "graded"]),
             ("phrase", ["--displacement", "graded", "--repeat-search", "transcript"]),
             ("acoustic", ["--displacement", "graded", "--repeat-search", "acoustic"])]
    if args.fifth_pass:
        names = [("acoustic", [*names[-1][1], "--missing-suggestions", "yes"])]
    if args.final_only:
        names = names[-1:]
    outputs, times = {}, {}
    for mode, options in names:
        output = target / f"{mode}-performance.json"
        times[mode] = run([*align, *waveform, *options, "--output", output], measured=True)
        outputs[mode] = output
    refined = target / "selective-performance.json"
    times["selective"] = run([args.binary, "refine", "--policy", "selective", "--report", outputs["acoustic"],
                              "--audio", audio, "--output", refined], measured=True)
    adaptive = target / "adaptive-performance.json"
    times["adaptive"] = run([args.binary, "refine", "--policy", "adaptive", "--report", outputs["acoustic"],
                             "--audio", audio, "--output", adaptive], measured=True)
    outputs.update({"selective": refined, "adaptive": adaptive, "duration": adaptive})
    if args.fifth_pass:
        tracked = target / "articulation-performance.json"
        times["articulation"] = run([args.binary, "refine", "--policy", "articulation", "--report", outputs["acoustic"],
                                     "--audio", audio, "--output", tracked], measured=True)
        outputs.update({"duration": tracked})
    performances = {"configurations": {}, "processing": times, "releaseTracking": args.fifth_pass,
                    "project": {key: context.get(key) for key in
                    ("sync", "unmatchedEdits", "correctedExportPresent", "asrEngine", "sourceWords")}}
    for mode, report in outputs.items():
        updated = target / f"{mode}.json"
        waveform_option = waveform if mode == "duration" else []
        times[f"enhance-{mode}"] = run([args.binary, "enhance", "--report", report, "--output", updated,
                                       "--duration-evidence", "yes" if mode == "duration" else "no", *waveform_option], measured=True)
        now = read(updated)
        original = asr_ranges(case, groups, now["sampleRate"])
        out = timeline(now, groups, "overlay")
        edits = {w["id"] for w in now["enhancement"]["words"] if "review" in w}
        review = {i for i, ids in groups.items() if any(i in edits for i in ids)}
        evaluated = {"diagnostics": diagnostics(now, groups, original, out, reference),
                     "estimatedWorkload": workload(reference, original, out, review) if reference else None,
                     "boundaryErrors": summarize(measure(reference, out), len(reference)) if reference else None}
        if annotation:
            evaluated["occurrences"] = occurrence_scores(annotation, now["performance"])
        if mode == "duration":
            evaluated["scoresForPooling"] = {"reference": reference, "baseline": original, "overlay": out, "review": sorted(review)}
        performances["configurations"][mode] = evaluated
    return name, performances


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("binary", "espeak", "output"):
        parser.add_argument(f"--{arg}", type=Path, required=True)
    parser.add_argument("--final-only", action="store_true", help="Run only the preselected final policy and spectral ablations.")
    parser.add_argument("--fifth-pass", action="store_true", help="Include review-only candidate retrieval and articulation tracking.")
    parser.add_argument("case", nargs="+", type=Path)
    args = parser.parse_args()
    args.binary, args.espeak = args.binary.resolve(), args.espeak.resolve()
    args.output.mkdir()
    results = dict(process(args, case) for case in args.case)
    pooled_reference, pooled_baseline, pooled_overlay, review = {}, {}, {}, set()
    for name, result in results.items():
        raw = result["configurations"]["duration"].pop("scoresForPooling")
        for grouped, dest in zip(("reference", "baseline", "overlay"), (pooled_reference, pooled_baseline, pooled_overlay)):
            dest.update({(name, key): span for key, span in raw[grouped].items()})
        review.update((name, key) for key in raw["review"])
    pooled = workload(pooled_reference, pooled_baseline, pooled_overlay, review) if pooled_reference else None
    if pooled:
        for tolerance, values in pooled.items():
            values["remainingTargetRegions"] = sum(result["configurations"]["duration"]["estimatedWorkload"][tolerance]["remainingTargetRegions"]
                                                   for result in results.values() if result["configurations"]["duration"]["estimatedWorkload"])
    shared = pooled_baseline.keys() & pooled_overlay.keys() & pooled_reference.keys()
    paired = {"asr": summarize(measure({i: pooled_reference[i] for i in shared}, pooled_baseline), len(shared)),
              "enhancement": summarize(measure({i: pooled_reference[i] for i in shared}, pooled_overlay), len(shared))}
    print(json.dumps({"cases": results, "estimatedWorkload": pooled, "pairedBoundaries": paired}, indent=2))


if __name__ == "__main__":
    main()
