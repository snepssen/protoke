"""E5d: label-free detection of repeated acoustic fragments (stutters, chopped repeats).

Method (no linguistic labels): onsets from spectral flux on the lead stem; segments between
consecutive onsets (40-450 ms); each segment described by MFCC 1-19 (c0 dropped, per-segment
mean removed, so gain and moderate pitch changes matter less); neighbouring segments compared
with length-normalised DTW.  A run of at least two consecutive similar segments is a
repetition candidate.

The similarity threshold is fitted on controlled fixtures built only from DEVELOPMENT audio:
  positives  a dev word fragment repeated 3x unchanged, -6 dB, +/-2 semitones, 0.8x/1.25x
             duration, low-pass filtered, tanh-distorted
  negatives  three different consecutive dev words; one long sustained dev word (sustain/vibrato
             control); a dev word followed by the same word from another singer stem (leak control)
Real-song results are then reported per excerpt against annotated 'repeat' events (only the
evaluation excerpt 07 contains them) and as unconfirmed detections elsewhere.
"""

import argparse
import warnings
warnings.filterwarnings("ignore")
import glob
import json
from pathlib import Path
import sys

import librosa
import numpy as np
import soundfile as sf
from scipy.signal import butter, sosfilt

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

SR = 16000


def mfcc(y):
    m = librosa.feature.mfcc(y=y, sr=SR, n_mfcc=20, n_fft=400, hop_length=80)[1:]
    return (m - m.mean(1, keepdims=True)).T


def dtw_cost(a, b):
    if len(a) < 2 or len(b) < 2 or not (np.isfinite(a).all() and np.isfinite(b).all()):
        return np.inf
    if (np.linalg.norm(a, axis=1) < 1e-6).any() or (np.linalg.norm(b, axis=1) < 1e-6).any():
        a, b = a + 1e-6, b + 1e-6
    D, wp = librosa.sequence.dtw(X=a.T, Y=b.T, metric="cosine")
    return float(D[-1, -1] / len(wp))


def segments(y, t0=0.0):
    on = librosa.onset.onset_detect(y=y, sr=SR, hop_length=80, units="time", backtrack=False, delta=0.05)
    segs = []
    for a, b in zip(on, list(on[1:]) + [len(y) / SR]):
        if 0.04 <= b - a <= 0.45:
            segs.append((a, b))
    return segs


def detect(y, thr, t0=0.0):
    segs = segments(y)
    feats = [mfcc(y[int(a * SR):int(b * SR)]) for a, b in segs]
    sim = [dtw_cost(feats[i], feats[i + 1]) < thr and segs[i + 1][0] - segs[i][1] < 0.08
           for i in range(len(segs) - 1)]
    runs, i = [], 0
    while i < len(sim):
        if sim[i]:
            j = i
            while j < len(sim) and sim[j]:
                j += 1
            runs.append({"start": t0 + segs[i][0], "end": t0 + segs[j][1], "count": j - i + 1})
            i = j
        else:
            i += 1
    return runs


def detect_lag(y, thr, t0=0.0):
    """Frame-level self-similarity: a region whose log-mel frames repeat at a lag of 60-400 ms for
    at least two periods, and which changes within the period (so a sustained vowel, which is
    similar to itself at every lag, does not count)."""
    M = librosa.power_to_db(librosa.feature.melspectrogram(y=y, sr=SR, n_fft=512, hop_length=160, n_mels=40) + 1e-10)
    M = M - M.mean(0, keepdims=True)
    M = M / (np.linalg.norm(M, axis=0, keepdims=True) + 1e-9)
    T = M.shape[1]
    hit = np.zeros(T, bool)
    for lag in range(6, 41, 2):
        if T <= 2 * lag:
            break
        sim = (M[:, lag:] * M[:, :-lag]).sum(0)
        half = (M[:, lag // 2:] * M[:, :-(lag // 2)]).sum(0)[:len(sim)]
        good = (sim > thr) & (sim - half > 0.25)
        k = np.convolve(good.astype(float), np.ones(lag) / lag, mode="same")
        span = k > 0.6
        idx = np.where(span)[0]
        for i in idx:
            hit[i:i + 2 * lag] |= True
    runs, i = [], 0
    while i < T:
        if hit[i]:
            j = i
            while j < T and hit[j]:
                j += 1
            if (j - i) * 0.01 >= 0.15:
                runs.append({"start": t0 + i * 0.01, "end": t0 + j * 0.01, "count": None})
            i = j
        else:
            i += 1
    return runs


def text_runs(ann):
    """Repetition reference from the annotation text: kind 'repeat', hyphenated repeated syllables,
    or the same word sung twice back to back (lead lane)."""
    import re
    norm = lambda t: re.sub(r"\W", "", t.lower())
    L = sorted([e for e in ann["events"] if e["source"] in ("lead", "both")], key=lambda e: e["songStart"])
    marks = []
    for i, e in enumerate(L):
        if e["kind"] == "repeat" or re.search(r"(\b\w+)-\1", e["text"].lower()):
            marks.append((e["songStart"], e["songEnd"]))
        if i and norm(e["text"]) and norm(e["text"]) == norm(L[i - 1]["text"]) and e["songStart"] - L[i - 1]["songEnd"] < 0.15:
            marks.append((L[i - 1]["songStart"], e["songEnd"]))
    for e in ann["events"]:
        if e["kind"] == "repeat" and e["source"] == "backing":
            marks.append((e["songStart"], e["songEnd"]))
    groups = []
    for a, b in sorted(marks):
        if groups and a - groups[-1]["end"] < 0.2:
            groups[-1]["end"] = max(b, groups[-1]["end"])
        else:
            groups.append({"start": a, "end": b})
    return groups


def transform(y, kind, rng):
    if kind == "identical":
        return y
    if kind == "gain":
        return y * 0.5
    if kind == "pitch":
        return librosa.effects.pitch_shift(y, sr=SR, n_steps=rng.choice([-2, 2]))
    if kind == "slower":
        return librosa.effects.time_stretch(y, rate=0.8)
    if kind == "faster":
        return librosa.effects.time_stretch(y, rate=1.25)
    if kind == "lowpass":
        return sosfilt(butter(4, 3000, fs=SR, output="sos"), y)
    if kind == "distort":
        return np.tanh(4 * y) / 4
    raise ValueError(kind)


def fixtures(corpus, cuts):
    """Fragments from development lead stems only, cut at annotated word times."""
    rng = np.random.default_rng(11)
    pos, neg = [], []
    for k in e4.DEV:
        ann = json.loads(next((corpus).glob(f"{k}*/*.annotations.json")).read_text())
        y, sr = sf.read(str(next(cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
        y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
        lb, sr2 = sf.read(str(next(cuts.glob(f"{k}*")) / "backing.wav"), dtype="float32", always_2d=True)
        lb = librosa.resample(lb.mean(1), orig_sr=sr2, target_sr=SR)
        origin = ann["start"] - 5.0
        W = [e for e in ann["events"] if e["source"] in ("lead", "both") and e["kind"] == "word"]
        cut = lambda e, src=y: src[int((e["songStart"] - origin) * SR):int((e["songEnd"] - origin) * SR)]
        short = [e for e in W if 0.08 <= e["songEnd"] - e["songStart"] <= 0.3]
        longw = [e for e in W if e["songEnd"] - e["songStart"] >= 0.9]
        for _ in range(12):
            e = short[rng.integers(len(short))]
            frag = cut(e)[:int(0.12 * SR)]
            gap = np.zeros(int(0.02 * SR), dtype=np.float32)
            for kind in ("identical", "gain", "pitch", "slower", "faster", "lowpass", "distort"):
                seq = [frag, gap, transform(frag, kind, rng), gap, transform(frag, kind, rng), gap]
                pos.append((kind, np.concatenate(seq).astype(np.float32)))
            a, b, c = (cut(short[rng.integers(len(short))]) for _ in range(3))
            neg.append(("different", np.concatenate([a, b, c])))
        for e in longw[:6]:
            neg.append(("sustain", cut(e)))
            neg.append(("leak", np.concatenate([cut(e)[:int(0.2 * SR)], cut(e, lb)[:int(0.2 * SR)]])))
    return pos, neg


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--cuts", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    pos, neg = fixtures(args.corpus, args.cuts)
    out = {}
    for method, fn, grid in (("onset-dtw", detect, np.arange(0.05, 0.6, 0.025)),
                             ("lag-selfsim", detect_lag, np.arange(0.3, 0.95, 0.05))):
        best = None
        for thr in grid:
            tp, fp = {}, {}
            for kind, y in pos:
                tp.setdefault(kind, []).append(bool(fn(y, thr)))
            for kind, y in neg:
                fp.setdefault(kind, []).append(bool(fn(y, thr)))
            rec = np.mean([v for l in tp.values() for v in l])
            far = np.mean([v for l in fp.values() for v in l])
            if best is None or rec - far > best["score"]:
                best = {"thr": float(thr), "score": float(rec - far), "recall": float(rec), "false_alarm": float(far),
                        "recall_by_kind": {k: float(np.mean(v)) for k, v in tp.items()},
                        "false_by_kind": {k: float(np.mean(v)) for k, v in fp.items()}}
        print(method, json.dumps(best), file=sys.stderr)
        real = {}
        for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
            ann = json.loads(Path(f).read_text())
            k = Path(f).parent.name[:2]
            y, sr = sf.read(str(next(args.cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
            y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
            origin = ann["start"] - 5.0
            runs = [r for r in fn(y, best["thr"], origin) if ann["start"] <= r["start"] < ann["start"] + ann["duration"]]
            groups = text_runs(ann)
            ov = lambda r, g: r["start"] < g["end"] + 0.05 and r["end"] > g["start"] - 0.05
            hit = [g for g in groups if any(ov(r, g) for r in runs)]
            tpd = [r for r in runs if any(ov(r, g) for g in groups)]
            sustained = [r for r in runs if any(ov(r, {"start": e["songStart"], "end": e["songEnd"]}) for e in ann["events"]
                                                if e["songEnd"] - e["songStart"] > 0.8) and r not in tpd]
            real[k] = {"detections": len(runs), "reference_runs": len(groups), "runs_found": len(hit),
                       "detections_on_reference": len(tpd), "false_on_sustained_words": len(sustained),
                       "runs": runs, "groups": groups, "found": hit}
            print(" ", k, {x: real[k][x] for x in ("detections", "reference_runs", "runs_found",
                                                   "detections_on_reference", "false_on_sustained_words")}, file=sys.stderr)
        out[method] = {"fit_on_dev_fixtures": best, "real": real}
    args.out.write_text(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
