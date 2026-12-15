"""Score E4 systems (and later E5 systems) with the E5 scorer.

Usage: e5_baseline.py --corpus CORPUS --observations DIR --report OUT.json [--extra NAME=FILE ...]
Extra systems are JSON files mapping excerpt id ("01".."08") to word lists.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

DEV, HELD = e4.DEV, e4.HELD
SHIFT = -0.077  # fitted on development in E4; frozen


def load(corpus, observations):
    anns = {Path(p).parent.name[:2]: json.loads(Path(p).read_text())
            for p in glob.glob(str(corpus / "0[1-8]*" / "*.annotations.json"))}
    obs = {Path(p).stem[:2]: json.loads(Path(p).read_text())["words"]
           for p in glob.glob(str(observations / "0*.json"))}
    return anns, obs


def base_systems(words):
    s = e4.systems(words)
    keep = {"A master only": s["A master only"], "C Suno lead": s["C Suno lead"],
            "E reconciled lead+backing": s["E reconciled lead+backing"],
            "H gap-gated lead+backing": s["H reconciled lead+backing, gap-gated"]}
    for name in list(keep):
        keep[name + " −77 ms"] = [dict(w, start=w["start"] + SHIFT, end=w["end"] + SHIFT) for w in keep[name]]
    return keep


def extras(ref, res):
    """Recovery of specific reference subsets."""
    found = {j for j, c in res["classes"].items() if c in ("exact", "normalised")}
    def frac(pred):
        idx = [j for j, r in enumerate(ref) if pred(r)]
        return [sum(1 for j in idx if j in found), len(idx)]
    return {"added": frac(lambda r: not r["prefilled"]),
            "backing_only": frac(lambda r: not ({"lead", "both"} & r["sources"])),
            "partial": frac(lambda r: r["kind"] == "partial"),
            "repeat": frac(lambda r: r["kind"] == "repeat")}


def run(systems_by_excerpt, refs, ids):
    per = {}
    for k in ids:
        for name, hyp in systems_by_excerpt[k].items():
            res = e5_score.score(hyp, refs[k])
            res["extras"] = extras(refs[k], res)
            res["e4_fix"] = e4.score(hyp, refs[k])["fix"]  # historical E4 scoring mode (greedy, 0.5 s window)
            per.setdefault(name, []).append(res)
    out = {}
    for name, rows in per.items():
        t = e5_score.summarise(rows)
        for key in rows[0]["extras"]:
            t[key] = [sum(r["extras"][key][0] for r in rows), sum(r["extras"][key][1] for r in rows)]
        t["per_excerpt_word_fix_100"] = [r["word_fix_100"] for r in rows]
        t["e4_fix_100"] = sum(r["e4_fix"] for r in rows)
        out[name] = t
    return out


def table(title, res):
    print(f"\n== {title}")
    print(f"{'system':34} {'P':>5} {'R':>5} {'exact':>5} {'sim':>4} {'disp':>4} {'miss':>4} {'dup':>4} {'ins':>4}"
          f" {'amb':>3} {'occF':>4} {'wF50':>4} {'wF100':>5} {'wF200':>5} {'bias':>5} {'on50':>4} {'onP95':>5}"
          f" {'off50':>5} {'on>200':>6} {'E4fix':>5} {'added':>7} {'back':>6} {'part':>6} {'rep':>6}")
    for name, t in res.items():
        print(f"{name:34} {t['precision']:5.2f} {t['recall']:5.2f} {t['exact']:5} {t['similar']:4} {t['displaced']:4}"
              f" {t['missing']:4} {t['duplicate']:4} {t['insertion']:4} {t['ambiguous']:3} {t['occurrence_fix']:4}"
              f" {t['word_fix_50']:4} {t['word_fix_100']:5} {t['word_fix_200']:5} {t['onset_bias_ms']:+5.0f}"
              f" {t['onset_median_ms']:4.0f} {t['onset_p95_ms']:5.0f} {t['offset_median_ms']:5.0f} {t['onset_over_200']:6}"
              f" {t['added'][0]:3}/{t['added'][1]:<3} {t['backing_only'][0]:2}/{t['backing_only'][1]:<3}"
              f" {t['partial'][0]:2}/{t['partial'][1]:<3} {t['repeat'][0]:2}/{t['repeat'][1]:<3}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--observations", type=Path, required=True)
    p.add_argument("--report", type=Path, required=True)
    p.add_argument("--extra", action="append", default=[])
    args = p.parse_args()
    anns, obs = load(args.corpus, args.observations)
    refs = {k: e4.reference(a) for k, a in anns.items()}
    systems = {k: base_systems(obs[k]) for k in obs}
    for spec in args.extra:
        name, path = spec.split("=", 1)
        data = json.loads(Path(path).read_text())
        for k in systems:
            if k in data:
                systems[k][name] = data[k]
    report = {"note": "E5 scorer; development 01-05 used for any fitting; evaluation 06-08 previously inspected (not blind).",
              "development": run(systems, refs, DEV), "evaluation": run(systems, refs, HELD)}
    args.report.write_text(json.dumps(report, indent=1, default=float))
    table("development 01-05", report["development"])
    table("evaluation 06-08 (inspected earlier, not blind)", report["evaluation"])


if __name__ == "__main__":
    main()
