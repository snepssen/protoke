"""E7a (anchor variant): stutters and repeats as backward matches of a recognised word's beginning.

Most annotated real repetitions are prefixes of the word that follows them ("c c c cl Clocked",
"ta ta take") or the word itself sung again.  For every anchor word of the frozen E6 timeline whose onset
two recognisers agree on (timing = music-ctc), the anchor's first d seconds (d = 60, 120, 200 ms and the
whole word) are used as templates and slid backwards over the 1.5 s before the anchor onset (and the
same distance forward after its end, for repeated words), at stretch factors 0.8 / 1 / 1.25.  Similarity:
mean frame-wise cosine of mean-removed log-mel (5 ms) or music-model hidden states (20 ms).
Peaks above theta, at least 0.6 d apart, become fragments; a run = anchor plus its matched fragments.
theta is chosen on development (runs found minus detections off reference); evaluation scored once.
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import warnings

warnings.filterwarnings("ignore")
import numpy as np
from scipy.signal import find_peaks

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e7_repeats as R  # noqa: E402

DURS = (0.06, 0.12, 0.2, None)
STRETCH = (0.8, 1.0, 1.25)


def resample_rows(X, n):
    if len(X) == n:
        return X
    idx = np.linspace(0, len(X) - 1, n)
    lo = np.floor(idx).astype(int)
    hi = np.minimum(lo + 1, len(X) - 1)
    w = (idx - lo)[:, None]
    return (1 - w) * X[lo] + w * X[hi]


def match_curve(X, t, tpl_a, tpl_b, lo, hi, hop):
    """Similarity of the template [tpl_a, tpl_b) at every start in [lo, hi), best over stretch factors.
    Frames are already mean-removed and unit-normalised, so a window score is the mean frame cosine."""
    from numpy.lib.stride_tricks import sliding_window_view as swv
    i0, i1 = np.searchsorted(t, [tpl_a, tpl_b])
    T = X[i0:max(i1, i0 + 2)]
    j0, j1 = np.searchsorted(t, [lo, hi])
    best_s, best_n = None, None
    for st in STRETCH:
        n = max(2, int(round(len(T) * st)))
        if j1 - j0 < n + 1:
            continue
        Tp = resample_rows(T, n)
        W = swv(X[j0:j1], n, axis=0)                       # (J, D, n)
        s = np.einsum("jdn,nd->j", W, Tp) / n
        if best_s is None:
            best_s, best_n = s, np.full(len(s), n)
        else:
            m = min(len(s), len(best_s))
            upd = s[:m] > best_s[:m]
            best_s, best_n = best_s[:m].copy(), best_n[:m].copy()
            best_s[upd], best_n[upd] = s[:m][upd], n
    if best_s is None:
        return np.array([]), np.array([]), np.array([])
    return t[j0:j0 + len(best_s)], best_s, best_n * hop


def control(X, t, tpl_a, tpl_b, hop, lo, hi, avoid, rng):
    """95th percentile of the template's similarity at random positions away from the anchor."""
    i0, i1 = np.searchsorted(t, [tpl_a, tpl_b])
    T = X[i0:max(i1, i0 + 2)]
    n = len(T)
    ok = [j for j in rng.integers(np.searchsorted(t, lo), max(np.searchsorted(t, hi) - n, np.searchsorted(t, lo) + 1), 300)
          if abs(t[j] - avoid) > 2.0]
    if len(ok) < 20:
        return 1.0
    s = [float((X[j:j + n] * T).sum(1).mean()) for j in ok[:150]]
    return float(np.percentile(s, 95))


def detect(sig, words, margin, feat, lo_s, hi_s, floor=0.3):
    X, t, hop = (sig.Ms, sig.tm, 0.005) if feat == "logmel" else (sig.H, sig.th, 0.02)
    rng = np.random.default_rng(7)
    runs = []
    for w in words:
        if w.get("lane") == "backing" or not (lo_s <= w["start"] < hi_s):
            continue
        frags = []
        for d in DURS:
            b = w["end"] if d is None else min(w["start"] + d, w["end"])
            if b - w["start"] < 2 * hop:
                continue
            ctl = control(X, t, w["start"], b, hop, lo_s, hi_s, w["start"], rng)
            thr = max(floor, ctl + margin)
            L = b - w["start"]
            for lo, hi in ((w["start"] - 1.5, w["start"] - 0.02), (w["end"] + 0.02, w["end"] + 1.5)):
                tt, ss, nn = match_curve(X, t, w["start"], b, lo, hi, hop)
                if len(ss) < 3:
                    continue
                pk, _ = find_peaks(ss, height=thr, distance=max(1, int(0.6 * L / hop)))
                for p in pk:
                    frags.append((float(tt[p]), float(tt[p] + nn[p]), float(ss[p] - ctl), d or 0.0))
        if not frags:
            continue
        frags.sort()
        keep = []
        for f in frags:
            if keep and f[0] < keep[-1][1] - 0.01:
                if f[2] > keep[-1][2]:
                    keep[-1] = f
                continue
            keep.append(f)
        before = [f for f in keep if f[1] <= w["start"] + 0.01]
        after = [f for f in keep if f[0] >= w["end"] - 0.01]
        chain, nxt = [], w["start"]
        for f in reversed(before):
            if nxt - f[1] <= 0.25:
                chain.insert(0, f)
                nxt = f[0]
        prv = w["end"]
        for f in after:
            if f[0] - prv <= 0.25:
                chain.append(f)
                prv = f[1]
        if chain:
            fr = sorted([(f[0], f[1]) for f in chain] + [(w["start"], w["end"])])
            runs.append({"start": fr[0][0], "end": fr[-1][1], "anchor": w["text"], "count": len(fr), "fragments": fr,
                         "class": "anchored-repeat", "scores": [f[2] for f in chain]})
    return R.merge([dict(r, strength=max(r["scores"])) for r in runs])


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--cuts", type=Path, required=True)
    ap.add_argument("--grapheme", type=Path, required=True)
    ap.add_argument("--timeline", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    W = json.loads(args.timeline.read_text())
    real = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        sig = R.Signal(next(args.cuts.glob(f"{k}*")) / "lead.wav", ann["start"] - 5.0, args.grapheme / f"{k}-lead-music-fp32-hidden.npz")
        real[k] = (ann, sig) + R.real_reference(ann)
    report = {}
    for feat in ("logmel", "hidden"):
        best = None
        for th in (0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5):
            rs = []
            for k in e4.DEV:
                ann, sig, groups, sus = real[k]
                rs.append(R.score(detect(sig, W[k], th, feat, ann["start"], ann["start"] + ann["duration"]), groups, sus))
            s = R.summarise(rs)
            v = s["runs_found"] - s["off_reference"]
            if best is None or v > best[0]:
                best = (v, th)
        th = best[1]
        out = {"theta": th}
        runs_all = {}
        for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
            rs = []
            for k in ids:
                ann, sig, groups, sus = real[k]
                runs = detect(sig, W[k], th, feat, ann["start"], ann["start"] + ann["duration"])
                runs_all[k] = {"runs": runs, "reference": groups}
                rs.append(R.score(runs, groups, sus))
            out[split] = R.summarise(rs)
        report[feat] = out
        (args.out / f"anchor-runs-{feat}.json").write_text(json.dumps(runs_all, indent=1, default=float))
        print(feat, json.dumps(out, default=float))
    (args.out / "anchor-repeats-report.json").write_text(json.dumps(report, indent=1, default=float))


if __name__ == "__main__" and "--joint" not in sys.argv:
    main()


# ---------------------------------------------------------------- two-representation agreement (E7a final)

def candidates(sig, words, feat, lo_s, hi_s):
    """All backward/forward template peaks with their margin over the anchor's own control (no threshold)."""
    X, t, hop = (sig.Ms, sig.tm, 0.005) if feat == "logmel" else (sig.H, sig.th, 0.02)
    rng = np.random.default_rng(7)
    out = {}
    for wi, w in enumerate(words):
        if w.get("lane") == "backing" or not (lo_s <= w["start"] < hi_s):
            continue
        for d in DURS:
            b = w["end"] if d is None else min(w["start"] + d, w["end"])
            if b - w["start"] < 2 * hop:
                continue
            ctl = control(X, t, w["start"], b, hop, lo_s, hi_s, w["start"], rng)
            L = b - w["start"]
            for lo, hi in ((w["start"] - 1.5, w["start"] - 0.02), (w["end"] + 0.02, w["end"] + 1.5)):
                tt, ss, nn = match_curve(X, t, w["start"], b, lo, hi, hop)
                if len(ss) < 3:
                    continue
                pk, _ = find_peaks(ss, height=0.3, distance=max(1, int(0.6 * L / hop)))
                for p in pk:
                    out.setdefault(wi, []).append((float(tt[p]), float(tt[p] + nn[p]), float(ss[p] - ctl), d or 0.0))
    return out


def combine(words, ch, cl, m_h, m_l):
    runs = []
    for wi, fr in ch.items():
        w = words[wi]
        ok = [f for f in fr if f[2] >= m_h and any(abs(g[0] - f[0]) <= 0.04 and g[2] >= m_l for g in cl.get(wi, []))]
        if not ok:
            continue
        ok.sort()
        keep = []
        for f in ok:
            if keep and f[0] < keep[-1][1] - 0.01:
                if f[2] > keep[-1][2]:
                    keep[-1] = f
                continue
            keep.append(f)
        before = [f for f in keep if f[1] <= w["start"] + 0.01]
        after = [f for f in keep if f[0] >= w["end"] - 0.01]
        chain, nxt = [], w["start"]
        for f in reversed(before):
            if nxt - f[1] <= 0.25:
                chain.insert(0, f); nxt = f[0]
        prv = w["end"]
        for f in after:
            if f[0] - prv <= 0.25:
                chain.append(f); prv = f[1]
        if chain:
            fr2 = sorted([(f[0], f[1]) for f in chain] + [(w["start"], w["end"])])
            runs.append({"start": fr2[0][0], "end": fr2[-1][1], "anchor": w["text"], "count": len(fr2), "fragments": fr2,
                         "class": "anchored-repeat", "strength": max(f[2] for f in chain)})
    return R.merge(runs)


def main_joint():
    ap = argparse.ArgumentParser()
    for a in ("corpus", "cuts", "grapheme", "timeline", "out"):
        ap.add_argument(f"--{a}", type=Path, required=True)
    ap.add_argument("--joint", action="store_true")
    args = ap.parse_args()
    import time
    W = json.loads(args.timeline.read_text())
    data = {}
    t0 = time.time()
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        sig = R.Signal(next(args.cuts.glob(f"{k}*")) / "lead.wav", ann["start"] - 5.0, args.grapheme / f"{k}-lead-music-fp32-hidden.npz")
        lo, hi = ann["start"], ann["start"] + ann["duration"]
        groups, sus = R.real_reference(ann)
        data[k] = (W[k], candidates(sig, W[k], "hidden", lo, hi), candidates(sig, W[k], "logmel", lo, hi), groups, sus)
        print(k, round(time.time() - t0, 1), file=sys.stderr)
    cand_s = time.time() - t0
    best = None
    grid = [(a, b) for a in (0.1, 0.15, 0.2, 0.25, 0.3, 0.4) for b in (0.0, 0.1, 0.2, 0.3, 0.4)]
    for mh, ml in grid:
        s = R.summarise([R.score(combine(*data[k][:3], mh, ml), *data[k][3:]) for k in e4.DEV])
        v = s["runs_found"] - s["off_reference"]
        if best is None or v > best[0]:
            best = (v, mh, ml)
    _, mh, ml = best
    rep = {"margin_hidden": mh, "margin_logmel": ml, "candidate_seconds_all_8": round(cand_s, 1)}
    runs_all = {}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        rs = []
        for k in ids:
            runs = combine(*data[k][:3], mh, ml)
            runs_all[k] = {"runs": runs, "reference": data[k][3]}
            rs.append(R.score(runs, *data[k][3:]))
        rep[split] = R.summarise(rs)
    # sensitivity: a looser setting, reported, not chosen
    for mh2, ml2 in ((0.15, 0.1), (0.2, 0.2)):
        for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
            rep.setdefault("sensitivity", {})[f"{mh2}/{ml2}/{split}"] = {
                x: v for x, v in R.summarise([R.score(combine(*data[k][:3], mh2, ml2), *data[k][3:]) for k in ids]).items()
                if x in ("runs_found", "reference_runs", "off_reference", "detections", "count_within1", "on_sustained")}
    (args.out / "anchor-joint-report.json").write_text(json.dumps(rep, indent=1, default=float))
    (args.out / "anchor-joint-runs.json").write_text(json.dumps(runs_all, indent=1, default=float))
    print(json.dumps(rep, indent=1, default=float))


if __name__ == "__main__" and "--joint" in sys.argv:
    main_joint()
