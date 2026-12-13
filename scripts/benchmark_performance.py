#!/usr/bin/env python3
"""Ablate performance reconstruction on cached stem evidence and evaluate fixture occurrences."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from time import perf_counter

from benchmark_protoke_projects import measure, summarize


def read(path):
    return json.loads(path.read_text())


MODES = ("performance", "regional", "repetitions", "hybrid")


def ranges(report, groups, field, spectral=False):
    decisions = {word["id"]: next((candidate for candidate in word["candidates"] if candidate["path"] == "spectral"),
                                  word.get(field)) if spectral else word.get(field)
                 for word in report["performance"]["words"]}
    rate = report["sampleRate"]
    result = {}
    for i, ids in groups.items():
        picked = [decisions.get(key) for key in ids]
        if all(picked):
            result[i] = (min(w["span"]["start"] for w in picked) / rate,
                         max(w["span"]["end"] for w in picked) / rate)
    return result


def launch(binary, case, recording, mode, target, espeak):
    invocation = [binary, "align", "--lyrics", case / "expected.txt", "--overrides", case / "pronunciations.json",
                  "--evidence", case / "evidence.json", "--mode", mode, "--output", target]
    if espeak:
        invocation += ["--espeak", espeak]
    anchors = case / "ranged-anchors.json"
    if anchors.is_file():
        invocation += ["--anchors", anchors]
    elif (case / "anchors.json").is_file():
        invocation += ["--anchors", case / "anchors.json"]
    if (case / "asr-words.json").is_file():
        invocation += ["--transcript", case / "asr-words.json"]
    if mode in {"repetitions", "hybrid"}:
        invocation += ["--waveform", recording]
    if sys.platform == "darwin":
        invocation = ["/usr/bin/time", "-l", *invocation]
    start = perf_counter()
    result = subprocess.run(invocation, capture_output=True, text=True)
    elapsed = perf_counter() - start
    if result.returncode:
        raise RuntimeError(result.stderr)
    rss = re.search(r"^\s*(\d+)\s+maximum resident set size", result.stderr, re.MULTILINE)
    return elapsed, int(rss[1]) if rss else None


def occurrence_scores(annotation, reconstruction):
    tolerance = annotation["sampleRate"] * 15 // 100
    def lexical(text):
        return "".join(re.findall(r"\w+", (text or "").casefold()))

    labels = {"repeated", "added", "possibleEcho", "partial"}
    output = {}
    for label in sorted(labels):
        truth = [item for item in annotation["events"] if item["kind"] == label]
        candidates = [item for item in reconstruction["events"] if item["kind"] == label]
        pairs = []
        for i, a in enumerate(truth):
            for j, b in enumerate(candidates):
                if a["unit"] != b["unit"] or a["sourceWordIDs"] != b["sourceWordIDs"]:
                    continue
                if label == "added" and lexical(a.get("text")) != lexical(b.get("text")):
                    continue
                distance = abs(a["span"]["start"] - b["span"]["start"])
                if distance <= a.get("boundaryToleranceSamples", tolerance):
                    pairs.append((distance, i, j))
        left, right, onset_errors, offset_errors = set(), set(), [], []
        for distance, i, j in sorted(pairs):
            if i not in left and j not in right:
                left.add(i)
                right.add(j)
                onset_errors.append(distance)
                offset_errors.append(abs(truth[i]["span"]["end"] - candidates[j]["span"]["end"]))
        output[label] = classification(len(left), len(candidates), len(truth))
        for boundary, errors in (("Onset", onset_errors), ("Offset", offset_errors)):
            output[label][f"matched{boundary}ErrorsMs"] = [round(x * 1000 / annotation["sampleRate"], 2) for x in errors]
    omitted = set(annotation["omittedSourceWordIDs"])
    proposed = {word["id"] for word in reconstruction["words"] if word["status"] == "omissionCandidate"}
    output["omitted"] = classification(len(omitted & proposed), len(proposed), len(omitted))
    printed = [item for item in reconstruction["events"] if item["kind"] in {"matched", "partial"}]
    expected = [item for item in annotation["events"] if item["kind"] in {"matched", "partial"}]
    keys = {tuple(item["sourceWordIDs"]): item["span"]["start"] for item in expected}
    distances = [abs(event["span"]["start"] - keys[tuple(event["sourceWordIDs"])]) for event in printed
                 if tuple(event["sourceWordIDs"]) in keys]
    output["primary"] = {"predicted": len(printed), "reference": len(expected),
                         "within150ms": sum(distance <= tolerance for distance in distances),
                         "falsePlacementsOfOmittedWords": sum(bool(set(event["sourceWordIDs"]) & omitted) for event in printed)}
    return output


def classification(matched, candidates, truth):
    return {"truePositive": matched, "predicted": candidates, "reference": truth,
            "precision": matched / candidates if candidates else None,
            "recall": matched / truth if truth else None}


def aggregate(cases, methods, reference):
    output = {}
    for name in methods:
        pooled = {(case, i): error for case, values in cases.items() for i, error in values.get(name, {}).items()}
        output[name] = summarize(pooled, sum(len(values) for values in reference.values()))
        baseline = {(case, i): err for case, values in cases.items()
                    for i, err in values["sameAudioASR"].items()}
        shared = pooled.keys() & baseline.keys()
        output[name]["sharedWithASR"] = summarize({i: pooled[i] for i in shared}, len(shared))
        output[name]["asrOnSameWords"] = summarize({i: baseline[i] for i in shared}, len(shared))
        output[name]["newWithin100ms"] = sum(i not in baseline and abs(err[0]) <= 100 for i, err in pooled.items())
        output[name]["asrCorrectNowOver100ms"] = sum(abs(baseline[i][0]) <= 100 and abs(pooled[i][0]) > 100 for i in shared)
        output[name]["asrCorrectNowOver500ms"] = sum(abs(baseline[i][0]) <= 100 and abs(pooled[i][0]) > 500 for i in shared)
        output[name]["asrCorrectUnplaced"] = sum(abs(err[0]) <= 100 and i not in pooled for i, err in baseline.items())
        output[name]["unplaced"] = output[name]["reference"] - len(pooled)
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--espeak", type=Path)
    parser.add_argument("--reports", type=Path, required=True, help="New directory for inspectable per-case reports.")
    parser.add_argument("--refinement-ablation", action="store_true", help="Compare onset, offset and selective proposals on stems.")
    parser.add_argument("case", nargs="+", type=Path)
    args = parser.parse_args()
    args.reports.mkdir()
    numeric, reference, output = {}, {}, {}
    for case in args.case:
        context = read(case / "context.json")
        key = context.get("name", case.parent.name)
        recording = Path(context["audio"])
        is_fixture = (case / "annotation.json").exists()
        output[key] = {"timing": {}, "occurrences": {}, "review": {}}
        baseline = read(case / "errors.json") if not is_fixture else {"methods": {"sameAudioASR": {}}}
        numeric[key] = baseline["methods"]
        if not is_fixture:
            output[key]["baselineSeconds"] = baseline.get("seconds", {})
        reference[key] = context.get("reference", {})
        case_reports = args.reports / key
        case_reports.mkdir()
        for mode in MODES:
            target = case_reports / f"{mode}.json"
            elapsed, peak = launch(args.binary.resolve(), case, recording, mode, target, args.espeak)
            output[key]["timing"][mode] = {"secondsIncludingEvidenceRead": elapsed, "peakRSSBytes": peak,
                                           "reusedAcousticEvidence": True}
            report = read(target)
            layer = report["performance"]
            output[key]["review"][mode] = {"candidateWords": sum(w.get("proposed") is not None for w in layer["words"]),
                                           "acceptedWords": sum(w.get("accepted") is not None for w in layer["words"]),
                                           "reviewWords": sum(w.get("accepted") is None or w["status"] == "ambiguous"
                                                              for w in layer["words"]),
                                           "allWords": len(layer["words"])}
            if is_fixture:
                output[key]["occurrences"][mode] = occurrence_scores(read(case / "annotation.json"), layer)
            else:
                field = "accepted" if mode == "hybrid" else "proposed"
                out = ranges(report, context["groups"], field)
                numeric[key][mode] = measure(reference[key], out)
                if mode == "hybrid":
                    numeric[key]["hybridProposed"] = measure(reference[key], ranges(report, context["groups"], "proposed"))
                    accepted = {
                        word["id"]: word.get("accepted") for word in layer["words"]
                    }
                    non_asr = {i: span for i, span in out.items() if all(
                        accepted.get(word_id) and accepted[word_id]["path"] != "asr"
                        for word_id in context["groups"][i]
                    )}
                    numeric[key]["hybridPhonetic"] = measure(reference[key], non_asr)
                if mode == "regional" and args.refinement_ablation:
                    for policy in ("onset", "offset", "selective"):
                        result_file = case_reports / f"regional-{policy}.json"
                        started = perf_counter()
                        subprocess.run([args.binary.resolve(), "refine", "--report", target, "--audio", recording,
                                        "--policy", policy, "--output", result_file], check=True)
                        name = f"regional-{policy}"
                        numeric[key][name] = measure(reference[key], ranges(read(result_file), context["groups"], field, spectral=True))
                        output[key]["timing"][name] = {"secondsIncludingReportRead": perf_counter() - started,
                                                       "reusedAcousticEvidence": True}
            print(f"{key}: {mode} completed", file=sys.stderr, flush=True)
        if not is_fixture:
            output[key]["boundaries"] = aggregate({key: numeric[key]}, numeric[key], {key: reference[key]})
    song_cases = {key: values for key, values in numeric.items() if reference[key]}
    methods = ("sameAudioASR", "acoustic", "anchored", "anchoredUnflagged", "refined", *MODES,
               "hybridProposed", "hybridPhonetic")
    if args.refinement_ablation:
        methods += tuple(f"regional-{policy}" for policy in ("onset", "offset", "selective"))
    total = aggregate(song_cases, methods, {key: reference[key] for key in song_cases}) if song_cases else {}
    fixture_results = [case["occurrences"] for case in output.values() if case["occurrences"]]
    occurrence_totals = {}
    if fixture_results:
        for mode in MODES:
            occurrence_totals[mode] = {}
            for kind in ("repeated", "added", "possibleEcho", "omitted", "partial"):
                values = [case[mode][kind] for case in fixture_results]
                occurrence_totals[mode][kind] = classification(*(sum(value[key] for value in values)
                    for key in ("truePositive", "predicted", "reference")))
    print(json.dumps({"aggregate": total, "fixtureOccurrences": occurrence_totals, "cases": output}, indent=2))


if __name__ == "__main__":
    main()
