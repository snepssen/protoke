"""E7a: joint fragment segmentation and repetition recognition from banded self-similarity.

Instead of segmenting first and comparing afterwards (E5/E6), repetition is found as a lag at which
the signal resembles itself, and the fragment boundaries are then placed where that lag-periodic
structure and local boundary evidence agree.

Two scales, never a full-song similarity matrix (only diagonals within a lag band are computed):
  short  40-band log-mel, 5 ms hop, lags 30-250 ms   (consonant retriggers, syllable stutters)
  long   music-model final hidden states, 20 ms hop, lags 100-1500 ms   (words, phrases)
For lag L: s_L(t) = cos(x_t, x_{t+L}); P_L(t) = mean of s_L over [t, t+L)   (one period matches the next)
Sustain control: C_L(t) = P_L(t) - P_{L/2}(t).  A sustained vowel is similar to itself at every lag,
so its contrast is near zero; "ta ta ta" at period L is dissimilar at L/2.
A run: frames where P_L > theta and C_L > gamma for at least two periods; per run the best lag wins
(runs of different scales/lags that overlap are merged, the strongest kept).
Boundaries: the phase within one period that maximises boundary evidence (hidden-state novelty +
spectral flux) at phase + n*L; then each boundary is moved within +/-25 % of L to the local maximum of
that evidence, so repeated fragments need not have equal durations.
Classification of a detected run (descriptive, not trained):
  retrigger  consecutive fragments near-identical (short-scale cos > 0.95) and duration ratio > 0.9
  echo       later fragments progressively quieter (> 4 dB per period) and overlapping a decay
  repeat     otherwise
theta and gamma are chosen on development excerpts only (runs found minus detections off reference).
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import time
import warnings

warnings.filterwarnings("ignore")
import librosa
import numpy as np
import soundfile as sf
from scipy.ndimage import uniform_filter1d

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_repeat  # noqa: E402

SR = 16000


def unit(X):
    X = X - X.mean(1, keepdims=True)
    return X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-9)


class Signal:
    def __init__(self, wav, origin, hidden_npz, start=None, end=None):
        y, sr = sf.read(str(wav), dtype="float32", always_2d=True)
        self.y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
        self.origin = origin
        M = np.log(librosa.feature.melspectrogram(y=self.y, sr=SR, n_fft=512, win_length=320, hop_length=80, n_mels=40) + 1e-8).T
        self.lvl = 10 * np.log10(np.exp(M).sum(1) + 1e-12)
        self.Ms = unit(M)
        self.tm = origin + np.arange(len(M)) * 0.005
        z = np.load(hidden_npz)
        m = json.loads(str(z["meta"]))
        self.H = unit(z["hidden"].astype(np.float32))
        self.th = m["frame0_master_s"] + 0.01 + np.arange(len(self.H)) * m["frame_hop_s"]
        flux = np.maximum(np.diff(M, axis=0, prepend=M[:1]), 0).mean(1)
        nov = np.zeros(len(self.H))
        nov[2:] = 1 - (self.H[2:] * self.H[:-2]).sum(1)
        ev = flux / (flux.std() + 1e-9) + np.interp(self.tm, self.th, nov / (nov.std() + 1e-9))
        self.boundary = uniform_filter1d(ev, 3)
        self.voiced = None


def lag_scores(X, lags):
    """P_L and C_L for each lag (in frames).  Memory O(len(lags) * T)."""
    T = len(X)
    P = np.full((len(lags), T), -1.0, np.float32)
    C = np.full((len(lags), T), -1.0, np.float32)
    cache = {}

    def per(L):
        if 2 * L >= T:
            return np.full(T, -1.0, np.float32)
        if L not in cache:
            s = np.full(T, -1.0, np.float32)
            s[:T - L] = (X[:T - L] * X[L:]).sum(1)
            p = np.full(T, -1.0, np.float32)
            c = np.convolve(s, np.ones(L) / L, mode="full")[L - 1:L - 1 + T]
            p[:T - 2 * L] = c[:T - 2 * L]
            cache[L] = p
        return cache[L]
    for i, L in enumerate(lags):
        P[i] = per(L)
        C[i] = P[i] - per(max(1, L // 2))
    return P, C


MODE = {"control": "half-lag"}


def periodic_articulation(sig, start, L, n):
    """Mean boundary evidence at the best phase of the period grid, minus the local median evidence.
    Positive when every period starts with an articulation (onset / hidden-state change)."""
    t, ev = sig.tm, sig.boundary
    i0, i1 = np.searchsorted(t, [start, start + n * L])
    base = float(np.median(ev[i0:max(i1, i0 + 1)]))
    best = -9
    for ph in np.arange(0, L, 0.005):
        idx = np.clip(np.searchsorted(t, [start + ph + q * L for q in range(n + 1)]), 0, len(t) - 1)
        best = max(best, float(ev[idx].min()))  # every period boundary must be an articulation
    return best - base


def runs_at(sig, scale, theta, gamma):
    if scale == "short":
        X, t0, hop, lags = sig.Ms, sig.tm[0], 0.005, list(range(6, 51, 2))
    else:
        X, t0, hop, lags = sig.H, sig.th[0], 0.02, list(range(5, 76, 2))
    if not hasattr(sig, "lagcache"):
        sig.lagcache = {}
    if scale not in sig.lagcache:
        sig.lagcache[scale] = lag_scores(X, lags)
    P, C = sig.lagcache[scale]
    good = (P > theta) & (C > gamma) if MODE["control"] == "half-lag" else (P > theta)
    found = []
    for i, L in enumerate(lags):
        g = good[i]
        j = 0
        T = len(g)
        while j < T:
            if g[j]:
                k = j
                while k < T and g[k]:
                    k += 1
                # P_L(t) covers [t, t+2L): the repeating stretch spans [j, k + 2L)
                span = (k - j) + 2 * L
                if span >= 2 * L + max(1, L // 2):
                    if MODE["control"] == "articulation":
                        n = max(2, int(round(span / L)))
                        if periodic_articulation(sig, t0 + j * hop, L * hop, n) <= gamma:
                            j = k
                            continue
                    found.append({"scale": scale, "lag_s": L * hop, "start": t0 + j * hop, "end": t0 + (k + 2 * L) * hop,
                                  "strength": float(P[i, j:k].mean() + C[i, j:k].mean())})
                j = k
            else:
                j += 1
    return found


def merge(cands):
    cands = sorted(cands, key=lambda r: -r["strength"])
    keep = []
    for r in cands:
        if any(r["start"] < q["end"] and r["end"] > q["start"] for q in keep):
            continue
        keep.append(r)
    return sorted(keep, key=lambda r: r["start"])


def place_boundaries(sig, r):
    L = r["lag_s"]
    n = max(2, int(round((r["end"] - r["start"]) / L)))
    t = sig.tm
    ev = sig.boundary
    best = None
    for ph in np.arange(0, L, 0.005):
        pts = [r["start"] + ph + q * L for q in range(n + 1)]
        idx = np.clip(np.searchsorted(t, pts), 0, len(t) - 1)
        s = ev[idx].sum()
        if best is None or s > best[0]:
            best = (s, pts)
    out = []
    for p in best[1]:
        i0, i1 = np.searchsorted(t, [p - 0.25 * L, p + 0.25 * L])
        if i1 > i0:
            out.append(float(t[i0 + int(np.argmax(ev[i0:i1]))]))
    out = sorted(set(round(x, 3) for x in out))
    frags = [(a, b) for a, b in zip(out, out[1:]) if b - a >= 0.02]
    return frags


def classify(sig, frags):
    def seg(a, b):
        i0, i1 = np.searchsorted(sig.tm, [a, b])
        return sig.Ms[i0:max(i1, i0 + 1)], sig.lvl[i0:max(i1, i0 + 1)]
    cos, dur, lvl = [], [], []
    for (a, b), (c, d) in zip(frags, frags[1:]):
        x, la = seg(a, b)
        y, lb = seg(c, d)
        n = min(len(x), len(y))
        cos.append(float((x[:n] * y[:n]).sum(1).mean()))
        dur.append(min(b - a, d - c) / max(b - a, d - c))
        lvl.append(float(lb.mean() - la.mean()))
    if not cos:
        return "repeat", {}
    feats = {"mean_cos": float(np.mean(cos)), "dur_ratio": float(np.mean(dur)), "level_step_db": float(np.mean(lvl))}
    if np.mean(lvl) < -4 and all(v < -2 for v in lvl):
        return "echo", feats
    if np.mean(cos) > 0.95 and np.mean(dur) > 0.9:
        return "retrigger", feats
    return "repeat", feats


def detect(sig, theta, gamma, lo=None, hi=None):
    c = runs_at(sig, "short", theta, gamma) + runs_at(sig, "long", theta, gamma)
    if lo is not None:
        c = [r for r in c if r["end"] > lo and r["start"] < hi]
    runs = merge(c)
    for r in runs:
        r["fragments"] = place_boundaries(sig, r)
        r["count"] = len(r["fragments"])
        r["class"], r["class_features"] = classify(sig, r["fragments"])
    return runs


def real_reference(ann):
    groups = e5_repeat.text_runs(ann)
    L = sorted([e for e in ann["events"] if e["source"] in ("lead", "both")], key=lambda e: e["songStart"])
    for g in groups:
        ev = [e for e in L if e["songStart"] >= g["start"] - 0.02 and e["songEnd"] <= g["end"] + 0.02]
        g["count"] = len(ev)
        g["bounds"] = sorted({e["songStart"] for e in ev} | {e["songEnd"] for e in ev})
    sustained = [{"start": e["songStart"], "end": e["songEnd"]} for e in L if e["songEnd"] - e["songStart"] > 0.8]
    return groups, sustained


def fixture_reference(fx):
    sr = fx["sampleRate"]
    groups, sustained, echoes = {}, [], []
    for e in fx["events"]:
        if e["lane"] != "lead":
            continue
        if e["group"]:
            g = groups.setdefault(e["group"], {"start": 9e9, "end": 0, "count": 0, "bounds": set(), "edit_bounds": set()})
            g["start"] = min(g["start"], e["start"] / sr)
            g["end"] = max(g["end"], e["end"] / sr)
            g["count"] += 1
            for side in ("start", "end"):
                g["bounds"].add(e[side] / sr)
                if e["boundary"][side] == "edit":
                    g["edit_bounds"].add(e[side] / sr)
        if e["kind"] in ("vocalise", "unvoiced") and (e["end"] - e["start"]) / sr > 0.8:
            sustained.append({"start": e["start"] / sr, "end": e["end"] / sr})
        if e["kind"] == "echo":
            echoes.append({"start": e["start"] / sr, "end": e["end"] / sr})
    out = []
    for g in groups.values():
        g["bounds"], g["edit_bounds"] = sorted(g["bounds"]), sorted(g["edit_bounds"])
        out.append(g)
    return out, sustained, echoes


def score(runs, groups, sustained, echoes=()):
    ov = lambda r, g: r["start"] < g["end"] + 0.05 and r["end"] > g["start"] - 0.05
    found = [g for g in groups if any(ov(r, g) for r in runs)]
    off = [r for r in runs if not any(ov(r, g) for g in groups)]
    res = {"reference_runs": len(groups), "runs_found": len(found), "detections": len(runs), "off_reference": len(off),
           "on_sustained": sum(any(ov(r, s) for s in sustained) for r in off),
           "on_echo": sum(any(ov(r, s) for s in echoes) for r in off), "count_exact": 0, "count_within1": 0,
           "boundary_err_ms": [], "edit_boundary_err_ms": []}
    for g in found:
        r = max((r for r in runs if ov(r, g)), key=lambda r: min(r["end"], g["end"]) - max(r["start"], g["start"]))
        res["count_exact"] += r["count"] == g["count"]
        res["count_within1"] += abs(r["count"] - g["count"]) <= 1
        pts = [p for f in r["fragments"] for p in f]
        if pts:
            for b in g["bounds"]:
                res["boundary_err_ms"].append(1000 * min(abs(b - p) for p in pts))
            for b in g.get("edit_bounds", []):
                res["edit_boundary_err_ms"].append(1000 * min(abs(b - p) for p in pts))
    return res


def summarise(rs):
    tot = {}
    for r in rs:
        for k, v in r.items():
            tot[k] = tot.get(k, [] if isinstance(v, list) else 0) + v
    for k in ("boundary_err_ms", "edit_boundary_err_ms"):
        e = np.array(tot.get(k, []))
        tot[k] = {"n": int(len(e)), "median": float(np.median(e)) if len(e) else None,
                  "within_20": int((e <= 20).sum()), "within_50": int((e <= 50).sum())}
    return tot


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--cuts", type=Path, required=True)
    ap.add_argument("--grapheme", type=Path, required=True)
    ap.add_argument("--fixtures", type=Path, required=True)
    ap.add_argument("--fixture-hidden", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--control", choices=("half-lag", "articulation"), default="half-lag")
    args = ap.parse_args()
    MODE["control"] = args.control
    args.out.mkdir(parents=True, exist_ok=True)
    real = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        sig = Signal(next(args.cuts.glob(f"{k}*")) / "lead.wav", ann["start"] - 5.0, args.grapheme / f"{k}-lead-music-fp32-hidden.npz")
        real[k] = (ann, sig) + real_reference(ann)
    fx = {}
    for d in sorted(args.fixtures.iterdir()):
        j = json.loads((d / "fixture.json").read_text())
        fx[d.name] = (Signal(d / "lead.wav", 0.0, args.fixture_hidden / f"{d.name}-lead.npz"),) + fixture_reference(j)
    gammas = (0.05, 0.1, 0.15, 0.2, 0.3, 0.4) if args.control == "half-lag" else (0.0, 0.25, 0.5, 1.0, 1.5, 2.0)
    grid = [(th, ga) for th in (0.5, 0.6, 0.7, 0.8, 0.85, 0.9) for ga in gammas]
    best = None
    t0 = time.time()
    for th, ga in grid:
        rs = []
        for k in e4.DEV:
            ann, sig, groups, sus = real[k]
            runs = detect(sig, th, ga, ann["start"], ann["start"] + ann["duration"])
            rs.append(score(runs, groups, sus))
        s = summarise(rs)
        val = s["runs_found"] - s["off_reference"]
        if best is None or val > best[0]:
            best = (val, th, ga, s)
    fit_s = time.time() - t0
    _, th, ga, _ = best
    report = {"theta": th, "gamma": ga, "fit_on": list(e4.DEV), "grid_search_s": round(fit_s, 1), "splits": {}, "per_excerpt": {}}
    examples = {}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        rs = []
        for k in ids:
            ann, sig, groups, sus = real[k]
            t1 = time.time()
            runs = detect(sig, th, ga, ann["start"], ann["start"] + ann["duration"])
            s = score(runs, groups, sus)
            s["seconds"] = round(time.time() - t1, 2)
            rs.append({x: v for x, v in s.items() if x != "seconds"})
            report["per_excerpt"][k] = {x: v for x, v in s.items() if not isinstance(v, list)}
            examples[k] = {"runs": runs, "reference": groups}
        report["splits"][split] = summarise(rs)
    cats = {"digital-edit": ("f01", "f02", "f04", "f05", "f06", "f07"), "repeated-word": ("f03",),
            "sustained": ("f08",), "echo": ("f09",), "processed": ("f10",), "speech": ("f11", "f14"),
            "leakage": ("f12",), "two-voices": ("f13",)}
    for cat, pre in cats.items():
        rs = []
        for name, (sig, groups, sus, echoes) in fx.items():
            if name.startswith(pre):
                runs = detect(sig, th, ga)
                rs.append(score(runs, groups, sus, echoes))
                examples[name] = {"runs": runs, "reference": groups}
        report["splits"][f"fixtures:{cat}"] = summarise(rs)
    # class labels of detections
    report["detected_classes"] = {}
    for k, ex in examples.items():
        for r in ex["runs"]:
            report["detected_classes"].setdefault(k, []).append(r["class"])
    report["control"] = args.control
    (args.out / f"repeats-report-{args.control}.json").write_text(json.dumps(report, indent=1, default=float))
    (args.out / f"repeats-runs-{args.control}.json").write_text(json.dumps(examples, indent=1, default=float))
    print(json.dumps({k: v for k, v in report.items() if k not in ("per_excerpt", "detected_classes")}, indent=1, default=float))


if __name__ == "__main__":
    main()
