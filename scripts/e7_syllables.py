"""E7c: can acoustic evidence count syllables inside a word, well enough to drive syllable animation?

Reference (approximate, disclosed): for each annotated lead word, the number of syllables is
  - the number of hyphen-separated parts when the annotator wrote them ("du-du-duu-dee" = 4), else
  - the number of vowel groups in its eSpeak IPA (dictionary syllables, not necessarily as performed).
No syllable *boundaries* are annotated, so only counts are measured.

Counters inside the annotated word interval (lead stem, cached E6 features, master music model):
  energy   peaks of the 80-1000 Hz band envelope (10 ms hop / 25 ms window), prominence >= p dB
  voiced   number of voiced stretches (pYIN probability > 0.5, gaps < 30 ms bridged)
  ev+vo    energy peaks that fall inside voiced stretches
  ctc      vowel letters emitted by the music model's greedy decode (aeiouy runs collapsed)
  duration round(duration / d), d fitted
Each counter's one parameter is fitted on development (exact-count accuracy); evaluation scored once.
Also reported: over-splitting of sustained words (> 0.8 s, one syllable) and the precision of the
"two counters agree" rule that would decide when syllable animation is reliable.
"""

import argparse
import glob
import json
from pathlib import Path
import re
import sys

import numpy as np
from scipy.signal import find_peaks

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402
import e6_features as F  # noqa: E402

VOW = F.VOW


def ref_count(text):
    t = text.strip()
    parts = [p for p in re.split(r"-", t) if re.search(r"\w", p)]
    if len(parts) > 1:
        return len(parts)
    p = e5_score.ipa(e4.norm(t)) or ""
    p = "".join(ch for ch in p if ch not in "ˈˌːˑ.‿")
    groups = re.findall(r"[" + "".join(VOW) + r"]+", p)
    return max(1, len(groups)) if p else None


def voiced_runs(t, v, a, b):
    i0, i1 = np.searchsorted(t, [a, b])
    on = v[i0:i1] > 0.5
    runs, cur = [], None
    for i, x in enumerate(on):
        if x and cur is None:
            cur = i
        if not x and cur is not None:
            runs.append((cur, i)); cur = None
    if cur is not None:
        runs.append((cur, len(on)))
    merged = []
    for r in runs:
        if merged and r[0] - merged[-1][1] <= 3:
            merged[-1] = (merged[-1][0], r[1])
        else:
            merged.append(r)
    return [(t[i0 + r[0]], t[min(i0 + r[1], len(t) - 1)]) for r in merged if r[1] - r[0] >= 3]


def energy_peaks(t, low, a, b, prom):
    i0, i1 = np.searchsorted(t, [a - 0.03, b + 0.03])
    seg = low[i0:i1]
    if len(seg) < 3:
        return []
    pk, _ = find_peaks(seg, prominence=prom, distance=6)
    return [t[i0 + p] for p in pk if a <= t[i0 + p] <= b]


def ctc_vowels(st, a, b):
    i0 = max(0, int((a - st["t0"]) / st["hop"]))
    i1 = int((b - st["t0"]) / st["hop"]) + 1
    ids = st["lp"][i0:i1].argmax(1)
    out, prev = [], -1
    for i in ids:
        if i != prev and i != st["blank"]:
            out.append(st["labels"][i] or "")
        prev = i
    s = "".join(out).lower()
    return len(re.findall(r"[aeiouyæøåäöü]+", s))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "features", "grapheme", "out"):
        ap.add_argument(f"--{x}", type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    rows = []
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        ann = json.loads(Path(f).read_text())
        z = np.load(args.features / f"{k}-lead.npz")
        t10, low = z["10__t"], z["10__low"]
        tp, vp = z["pitch__t"], z["pitch__voicing"]
        g = np.load(args.grapheme / f"{k}-master-music-int8.npz", allow_pickle=False)
        m = json.loads(str(g["meta"]))
        st = {"lp": g["logprobs"], "t0": m["frame0_master_s"] + 0.01 - 0.0657, "hop": m["frame_hop_s"], "blank": m["blank"], "labels": m["labels"]}
        for e in ann["events"]:
            if e["source"] not in ("lead", "both") or not e["text"].strip():
                continue
            n = ref_count(e["text"])
            if n is None:
                continue
            a, b = e["songStart"], e["songEnd"]
            vr = voiced_runs(tp, vp, a, b)
            rows.append({"k": k, "dev": k in e4.DEV, "text": e["text"], "kind": e.get("kind"), "ref": n, "dur": b - a,
                         "voiced": len(vr), "ctc": ctc_vowels(st, a, b),
                         "peaks": {p: energy_peaks(t10, low, a, b, p) for p in (1, 2, 3, 4, 6)}, "vr": vr})
    dev = [r for r in rows if r["dev"]]
    ev = [r for r in rows if not r["dev"]]

    def counters(r, P):
        pk = r["peaks"][P["energy"]]
        pk2 = r["peaks"][P["ev+vo"]]
        evo = sum(any(s - 0.02 <= p <= e2 + 0.02 for s, e2 in r["vr"]) for p in pk2)
        return {"energy": max(1, len(pk)), "voiced": max(1, r["voiced"]), "ev+vo": max(1, evo), "ctc": max(1, r["ctc"]),
                "duration": max(1, int(round(r["dur"] / P["duration"])))}

    fit = {}
    for name, grid in (("energy", (1, 2, 3, 4, 6)), ("ev+vo", (1, 2, 3, 4, 6)), ("duration", (0.15, 0.2, 0.25, 0.3, 0.35, 0.4))):
        best = None
        for gv in grid:
            P = {"energy": 3, "ev+vo": 3, "duration": 0.25, name: gv}
            acc = np.mean([counters(r, P)[name] == r["ref"] for r in dev])
            if best is None or acc > best[0]:
                best = (acc, gv)
        fit[name] = best[1]
    P = {"energy": fit["energy"], "ev+vo": fit["ev+vo"], "duration": fit["duration"]}

    def table(rs):
        out = {}
        for name in ("energy", "voiced", "ev+vo", "ctc", "duration"):
            c = np.array([counters(r, P)[name] for r in rs])
            ref = np.array([r["ref"] for r in rs])
            multi = ref > 1
            sus = np.array([r["dur"] > 0.8 and r["ref"] == 1 for r in rs])
            out[name] = {"exact": float(np.mean(c == ref)), "within1": float(np.mean(abs(c - ref) <= 1)),
                         "exact_multi": float(np.mean((c == ref)[multi])) if multi.any() else None,
                         "n_multi": int(multi.sum()),
                         "oversplit_sustained": float(np.mean((c > 1)[sus])) if sus.any() else None, "n_sustained": int(sus.sum())}
        # agreement rule: syllable animation only where two independent counters agree
        for pair in (("ev+vo", "ctc"), ("energy", "ctc"), ("voiced", "ctc")):
            ag = [r for r in rs if counters(r, P)[pair[0]] == counters(r, P)[pair[1]]]
            agm = [r for r in ag if r["ref"] > 1]
            out[f"agree:{pair[0]}+{pair[1]}"] = {
                "coverage": len(ag) / len(rs), "precision": float(np.mean([counters(r, P)[pair[0]] == r["ref"] for r in ag])) if ag else None,
                "coverage_multi": len(agm) / max(1, sum(r["ref"] > 1 for r in rs)),
                "precision_multi": float(np.mean([counters(r, P)[pair[0]] == r["ref"] for r in agm])) if agm else None}
        out["n_words"] = len(rs)
        out["always_one"] = float(np.mean([r["ref"] == 1 for r in rs]))
        return out

    rep = {"fitted": P, "development": table(dev), "evaluation": table(ev),
           "per_kind_eval": {}}
    for kind in sorted({r["kind"] for r in ev if r["kind"]}):
        rs = [r for r in ev if r["kind"] == kind]
        if len(rs) >= 5:
            rep["per_kind_eval"][kind] = {n: v["exact"] for n, v in table(rs).items() if isinstance(v, dict) and "exact" in v}
    (args.out / "syllables-report.json").write_text(json.dumps(rep, indent=1, default=float))
    print(json.dumps(rep, indent=1, default=float))


if __name__ == "__main__":
    main()
