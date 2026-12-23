"""Score archived word-timing proposals on today's published and displayed timelines.

The eight E3 excerpts, their scorer and their denominators are those of E5–E13.
Every excerpt has been inspected in earlier passes, so nothing here is a blind
test. Nothing is fitted: E12 and E13 supply their saved decisions unchanged.

    PROTOKE_RESEARCH=... python scripts/timing_reconciliation.py [output.json]
"""
import json
import os
from pathlib import Path
import sys

sys.path[:0] = [str(Path(__file__).parents[1]), str(Path(__file__).parent)]
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402
import performance_timing  # noqa: E402

ROOT = Path(os.environ["PROTOKE_RESEARCH"])
RUNS = ROOT / "runs"
IDS = [*e4.DEV, *e4.HELD]


def read(path):
    return json.loads(Path(path).read_text())


def excerpt(k):
    """Annotation, reference, music-pass words and speech-only words on the master clock."""
    folder = next((ROOT / "corpora/annotation-e3").glob(k + "*"))
    note = read(next(folder.glob("*.annotations.json")))
    origin = note["start"] - 5
    end = note["start"] + note["duration"]
    words = [dict(w, start=w["start"] + origin, end=w["end"] + origin)
             for w in read(RUNS / f"e33/phoneme/new/{k}-performance.json")["before"]]
    return e4.reference(note), [w for w in words if w["end"] > note["start"] and w["start"] < end]


def proposal(k, words, phase):
    """The saved E12 or E13 edges put on today's copy of the same words."""
    prior = {(row["index"], row["side"]): row for row in read(RUNS / f"e12/{k}-decisions.json")}
    if phase == "e12":
        edges = {key: row["estimate"] for key, row in prior.items()}
    else:
        saved = read(RUNS / ("e13/dev-selected.json" if k in e4.DEV else "e13/evaluation-selected.json"))[k]
        edges = {(row["index"], side): row[name] / row["rate"]
                 for row in saved for side, name in enumerate(("startSample", "endSample"))}
    found = {round(w["start"], 3): i for i, w in enumerate(words)}
    result = [dict(w) for w in words]
    matched = 0
    for (index, side), row in prior.items():
        if side:
            continue
        i = next((found[t] for shift in (0, -.001, .001) if (t := round(row["prior"] + shift, 3)) in found), None)
        if i is None or words[i]["text"].casefold() != row["word"].casefold():
            continue
        matched += 1
        start, end = edges[index, 0], edges[index, 1]
        if end > start:
            result[i].update(start=start, end=end)
    return sorted(result, key=lambda w: w["start"]), matched, len(prior) // 2


def correct(words, reference):
    """The reference edges placed within 100 ms, as (reference, side)."""
    scored = e5_score.score(words, reference)
    return scored, {(j, side) for i, j in scored["pairs"] if scored["classes"][j] in ("exact", "normalised", "similar")
                    for side in ("start", "end") if abs(words[i][side] - reference[j][side]) <= .1}


def main():
    table, coverage = {}, {}
    base = {}
    for k in IDS:
        reference, words = excerpt(k)
        systems = {"speech recogniser + music model (published)": words}
        for phase in ("e12", "e13"):
            systems[phase + " (published)"], matched, total = proposal(k, words, phase)
            coverage[f"{phase}/{k}"] = [matched, total]
        for name, value in list(systems.items()):
            systems[name.replace("published", "displayed")] = performance_timing.display(value)[0]
        for name, value in systems.items():
            value = [w for w in value if w["end"] > w["start"]]
            table.setdefault(name, {})[k] = correct(value, reference)
    names = list(table)
    result = {}
    for name in names:
        against = names[0] if "published" in name else names[0].replace("published", "displayed")
        rows = {}
        for label, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
            s = e5_score.summarise([table[name][k][0] for k in ids])
            gained = {side: 0 for side in ("start", "end")}
            lost = dict(gained)
            for k in ids:
                for _, side in table[name][k][1] - table[against][k][1]:
                    gained[side] += 1
                for _, side in table[against][k][1] - table[name][k][1]:
                    lost[side] += 1
            rows[label] = dict(fixes100=s["word_fix_100"], fixes200=s["word_fix_200"], missing=s["missing"],
                               references=s["ref"], recovered=gained, damaged=lost)
        result[name] = dict(rows, comparedWith=against)
    first, shown = names[0], names[0].replace("published", "displayed")
    result["displaying instead of publishing"] = {
        label: {side: dict(
            recovered=sum(sum(q[1] == side for q in table[shown][k][1] - table[first][k][1]) for k in ids),
            damaged=sum(sum(q[1] == side for q in table[first][k][1] - table[shown][k][1]) for k in ids))
            for side in ("start", "end")} for label, ids in (("development", e4.DEV), ("evaluation", e4.HELD))}
    for name, row in result.items():
        print(name, json.dumps(row))
    if len(sys.argv) > 1:
        Path(sys.argv[1]).write_text(json.dumps(dict(
            schema="protoke.timing-reconciliation/1", tolerance=.1, matchedWords=coverage, systems=result), indent=1))
    print({k: v for k, v in coverage.items() if v[0] != v[1]})


if __name__ == "__main__":
    main()
