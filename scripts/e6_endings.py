"""E6e: word-ending proposals on top of the frozen M3 timeline (onsets never move).

Cues on the lead stem near each word's current (Parakeet) end, searched in [end - 0.25 s, end + 0.30 s]
and never before the word's own onset + 40 ms; a cue may run past the next word's onset (overlap allowed):
  voiced   end of the voiced (pYIN) run that contains or precedes the current end
  decay    first frame after the word's low-band peak where it falls `drop` dB below that peak
  fric     strongest falling edge of high-minus-low band energy (5 ms hop) — final fricatives
  release  strongest broadband high-band transient (2 ms hop) — final plosive release
  ctc      music-model greedy end (+61 ms, development calibration from E5)
For every final-phone class (eSpeak), development excerpts choose either "keep M3" or one cue with a
median correction, by the number of offsets more than 100 ms out.  Evaluation is reported once.
Offsets are scored separately from onsets at 20 / 50 / 100 / 200 / 500 ms.  The annotated ends were
placed by ear and eye; they mark where the annotator heard the word end, which may include part of a
decay, and 20 ms is below the precision that can be claimed for them.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_recover  # noqa: E402
import e5_score  # noqa: E402
import e6_features as F  # noqa: E402

TH = (0.02, 0.05, 0.1, 0.2, 0.5)
LO, HI = -0.25, 0.30


def cue_times(w, nxt, f, G):
    end, on = w["end"], w["start"]
    lo, hi = max(on + 0.04, end + LO), end + HI
    out = {}
    t, v = f["pitch__t"], f["pitch__voicing"]
    i0, i1 = np.searchsorted(t, [lo, hi])
    if i1 > i0:
        seg = v[i0:i1] >= 0.5
        j = np.searchsorted(t, end) - i0
        j = min(max(j, 0), len(seg) - 1)
        if seg[j]:
            while j < len(seg) - 1 and seg[j + 1]:
                j += 1
            out["voiced"] = float(t[i0 + j] + 0.01)
        else:
            k = j
            while k > 0 and not seg[k]:
                k -= 1
            if seg[k]:
                out["voiced"] = float(t[i0 + k] + 0.01)
    t10, low = f["10__t"], f["10__low"]
    a, b = np.searchsorted(t10, [on, end])
    if b > a:
        pk = a + int(np.argmax(low[a:b]))
        for drop in (10, 20):
            j = pk
            while j < len(low) - 1 and t10[j] < hi and low[j] > low[pk] - drop:
                j += 1
            if t10[j] >= lo:
                out[f"decay{drop}"] = float(t10[j])
    t5, hilo = f["5__t"], f["5__hilo"]
    i0, i1 = np.searchsorted(t5, [lo, hi])
    if i1 - i0 > 3:
        g = np.gradient(F.uniform_filter1d(hilo[i0:i1], 2))
        out["fric"] = float(t5[i0 + int(np.argmin(g))])
    t2, high = f["2__t"], f["2__high"]
    i0, i1 = np.searchsorted(t2, [lo, hi])
    if i1 - i0 > 3:
        g = np.gradient(F.uniform_filter1d(high[i0:i1], 2))
        out["release"] = float(t2[i0 + int(np.argmax(g))])
    c = [g for g in G if e4.norm(g["text"]) == e4.norm(w["text"]) and g["start"] < w["end"] and g["end"] > w["start"]]
    if c:
        out["ctc"] = c[0]["end"] + 0.061
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--cache", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--M3", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    M3 = json.loads(args.M3.read_text())
    rows = []
    for k in sorted(anns):
        ref = e4.reference(anns[k])
        f = F.load_cache(args.cache, k, "lead", None, None)
        flat = {}
        for cfg, d in f.items():
            for nm, v in d.items():
                flat[f"{cfg}__{nm}"] = v
        G = e5_recover.greedy_words(args.grapheme / f"{k}-master-music-int8.npz")
        words = M3[k]
        res = e5_score.score(words, ref)
        for i, j in res["pairs"]:
            if res["classes"][j] not in ("exact", "normalised"):
                continue
            w = words[i]
            _, last = F.classes(w["text"])
            nxt = next((x for x in words if x["start"] > w["start"]), None)
            rows.append({"excerpt": k, "i": i, "class": last or "other", "ref_end": ref[j]["end"],
                         "ref_start": ref[j]["start"], "m3_end": w["end"], "cues": cue_times(w, nxt, flat, G)})
    cues = ("voiced", "decay10", "decay20", "fric", "release", "ctc")
    choice = {}
    for cls in sorted({r["class"] for r in rows}):
        dev = [r for r in rows if r["class"] == cls and r["excerpt"] in e4.DEV]
        base = sum(abs(r["m3_end"] - r["ref_end"]) > 0.1 for r in dev)
        best = ("keep", 0.0, base)
        for c in cues:
            have = [r for r in dev if c in r["cues"]]
            if len(have) < 10:
                continue
            corr = float(np.median([r["ref_end"] - r["cues"][c] for r in have]))
            bad = sum(abs((r["cues"][c] + corr if c in r["cues"] else r["m3_end"]) - r["ref_end"]) > 0.1 for r in dev)
            if bad < best[2]:
                best = (c, corr, bad)
        choice[cls] = {"cue": best[0], "correction_s": best[1], "dev_offsets_over_100": best[2], "dev_keep": base,
                       "n_dev": len(dev)}

    def proposal(r, policy):
        if policy == "keep":
            return r["m3_end"]
        if policy == "chosen":
            c = choice[r["class"]]
            return r["cues"][c["cue"]] + c["correction_s"] if c["cue"] in r["cues"] else r["m3_end"]
        return r["cues"].get(policy, r["m3_end"] - 0.0) if policy in r["cues"] else r["m3_end"]

    report = {"choice_per_final_class": choice, "results": {}}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        sel = [r for r in rows if r["excerpt"] in ids]
        for policy in ("keep", "chosen") + cues:
            if policy in cues:  # uncalibrated single cue, median-corrected on development (all classes)
                have = [r for r in rows if r["excerpt"] in e4.DEV and policy in r["cues"]]
                corr = float(np.median([r["ref_end"] - r["cues"][policy] for r in have])) if have else 0.0
                err = np.array([(r["cues"][policy] + corr if policy in r["cues"] else r["m3_end"]) - r["ref_end"] for r in sel])
            else:
                err = np.array([proposal(r, policy) - r["ref_end"] for r in sel])
            keep = np.array([r["m3_end"] - r["ref_end"] for r in sel])
            out = {f"over_{int(t * 1000)}": int((np.abs(err) > t).sum()) for t in TH}
            out.update(n=len(sel), median_ms=float(np.median(np.abs(err)) * 1000), p95_ms=float(np.percentile(np.abs(err), 95) * 1000),
                       bias_ms=float(np.median(err) * 1000),
                       degraded_100=int(((np.abs(keep) <= 0.1) & (np.abs(err) > 0.1)).sum()),
                       corrected_100=int(((np.abs(keep) > 0.1) & (np.abs(err) <= 0.1)).sum()))
            per = {}
            for cls in sorted({r["class"] for r in sel}):
                idx = [q for q, r in enumerate(sel) if r["class"] == cls]
                per[cls] = [int((np.abs(err[idx]) > 0.1).sum()), int((np.abs(keep[idx]) > 0.1).sum()), len(idx)]
            out["per_class_over100_vs_keep"] = per
            report["results"].setdefault(split, {})[policy] = out
    # oracle: is any calibrated cue within 100 ms where M3's end is more than 100 ms out?
    corr = {c: float(np.median([r["ref_end"] - r["cues"][c] for r in rows if r["excerpt"] in e4.DEV and c in r["cues"]]))
            for c in cues}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        bad = [r for r in rows if r["excerpt"] in ids and abs(r["m3_end"] - r["ref_end"]) > 0.1]
        ok = [r for r in bad if any(abs(r["cues"][c] + corr[c] - r["ref_end"]) <= 0.1 for c in cues if c in r["cues"])]
        report.setdefault("oracle", {})[split] = {"m3_ends_over_100": len(bad), "some_cue_within_100": len(ok)}
    args.out.write_text(json.dumps(report, indent=1))
    print(report["oracle"])
    print(json.dumps(choice, indent=1))
    for split, d in report["results"].items():
        print("==", split)
        for policy, o in d.items():
            print(f"  {policy:8}", {k: v for k, v in o.items() if k != "per_class_over100_vs_keep"})


if __name__ == "__main__":
    main()
