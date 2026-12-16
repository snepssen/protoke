"""E6g: does any representation separate repeated fragments from different neighbouring sounds?

E5's MFCC-DTW detector worked on constructed repetitions but found 1 of 9 real repetition runs.  This
script does not tune a detector; it measures, per representation, whether repeated fragments are
more similar to each other than different neighbouring sounds are, given the annotated intervals:

  positives  consecutive lead events of one repetition run (kind repeat/partial, or the same
             normalised text / a prefix of it, less than 0.5 s apart); fixtures: events of one group
  negatives  consecutive lead words with different text (both under 0.6 s, gap under 0.3 s)
  sustain    the two halves of one long event (over 0.8 s) — a sustained sound is self-similar,
             which a repetition detector must not mistake for repetition

Representations (all on the lead stem):
  mfcc_dtw     MFCC 1-19, per-segment mean removed, cosine DTW (E5)
  logmel_dtw   40-band log-mel, per-segment mean removed, cosine DTW
  attack       correlation of the first 60 ms of the 2 ms high-band (2-8 kHz) envelope (transient shape)
  voicing      |difference of mean pYIN voicing probability|  (smaller = more similar)
  hidden_mean  cosine between mean music-model final hidden states (20 ms frames)
  hidden_dtw   cosine DTW between hidden-state sequences
  dur_ratio    min/max duration
AUC = probability that a random positive pair is more similar than a random negative pair.
The segments come from the annotation, so this measures evidence, not detection: a detector must
also find the segment boundaries itself.
"""

import argparse
import glob
import json
from pathlib import Path
import re
import sys
import warnings

warnings.filterwarnings("ignore")
import librosa
import numpy as np
import soundfile as sf
from scipy.signal import butter, sosfilt
from sklearn.metrics import roc_auc_score

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

SR = 16000
norm = lambda t: re.sub(r"[^a-zæøåäöü]", "", t.lower())


def dtw(a, b):
    if len(a) < 2 or len(b) < 2:
        return np.nan
    a, b = a + 1e-6, b + 1e-6
    D, wp = librosa.sequence.dtw(X=a.T, Y=b.T, metric="cosine")
    return float(D[-1, -1] / len(wp))


class Source:
    def __init__(self, wav, origin, hidden_npz):
        y, sr = sf.read(str(wav), dtype="float32", always_2d=True)
        self.y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
        self.origin = origin
        env = sosfilt(butter(4, [2000, 7900], "band", fs=SR, output="sos"), self.y) ** 2
        self.att = np.sqrt(np.convolve(env, np.ones(32) / 32, mode="same")[::32])  # 2 ms
        z = np.load(hidden_npz)
        m = json.loads(str(z["meta"]))
        self.H = z["hidden"].astype(np.float32)
        self.h0, self.hh = m["frame0_master_s"] + 0.01, m["frame_hop_s"]
        f0, vf, vp = librosa.pyin(self.y, fmin=70, fmax=1100, sr=SR, frame_length=1024, hop_length=160)
        self.vp = np.nan_to_num(vp)

    def seg(self, a, b):
        i0, i1 = int((a - self.origin) * SR), int((b - self.origin) * SR)
        y = self.y[max(0, i0):max(i1, i0 + 400)]
        mf = librosa.feature.mfcc(y=y, sr=SR, n_mfcc=20, n_fft=400, hop_length=80)[1:]
        lm = np.log(librosa.feature.melspectrogram(y=y, sr=SR, n_fft=400, hop_length=80, n_mels=40) + 1e-8)
        j0, j1 = int((a - self.h0) / self.hh), int(np.ceil((b - self.h0) / self.hh))
        H = self.H[max(0, j0):max(j1, j0 + 1)]
        k0 = int((a - self.origin) / 0.002)
        v0, v1 = int((a - self.origin) / 0.01), int((b - self.origin) / 0.01)
        return {"mf": (mf - mf.mean(1, keepdims=True)).T, "lm": (lm - lm.mean(1, keepdims=True)).T, "H": H,
                "att": self.att[max(0, k0):k0 + 30], "v": float(self.vp[v0:max(v1, v0 + 1)].mean()), "dur": b - a}


def compare(p, q):
    hm = lambda H: H.mean(0)
    c = lambda u, v: float(np.dot(u, v) / (np.linalg.norm(u) * np.linalg.norm(v) + 1e-9))
    att = float(np.corrcoef(p["att"], q["att"])[0, 1]) if len(p["att"]) == len(q["att"]) == 30 else np.nan
    return {"mfcc_dtw": -dtw(p["mf"], q["mf"]), "logmel_dtw": -dtw(p["lm"], q["lm"]), "attack": att,
            "voicing": -abs(p["v"] - q["v"]), "hidden_mean": c(hm(p["H"]), hm(q["H"])),
            "hidden_dtw": -dtw(p["H"], q["H"]), "dur_ratio": min(p["dur"], q["dur"]) / max(p["dur"], q["dur"])}


def real_pairs(ann):
    L = sorted([e for e in ann["events"] if e["source"] in ("lead", "both")], key=lambda e: e["songStart"])
    pos, neg, sus = [], [], []
    for a, b in zip(L, L[1:]):
        ta, tb = norm(a["text"]), norm(b["text"])
        gap = b["songStart"] - a["songEnd"]
        rep_kind = a["kind"] in ("repeat", "partial") or b["kind"] in ("repeat", "partial")
        same = ta and tb and (ta == tb or (rep_kind and (tb.startswith(ta) or ta.startswith(tb))))
        if same and gap < 0.5:
            pos.append((a, b))
        elif ta and tb and ta != tb and a["kind"] == b["kind"] == "word" and gap < 0.3 \
                and a["songEnd"] - a["songStart"] < 0.6 and b["songEnd"] - b["songStart"] < 0.6:
            neg.append((a, b))
    for e in L:
        d = e["songEnd"] - e["songStart"]
        if d > 0.8:
            m = e["songStart"] + d / 2
            sus.append(({"songStart": e["songStart"], "songEnd": m}, {"songStart": m, "songEnd": e["songEnd"]}))
    return pos, neg, sus


def auc(pos, neg, key):
    p = [x[key] for x in pos if np.isfinite(x[key])]
    n = [x[key] for x in neg if np.isfinite(x[key])]
    if len(p) < 3 or len(n) < 3:
        return None
    return round(float(roc_auc_score([1] * len(p) + [0] * len(n), p + n)), 3)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--cuts", type=Path, required=True)
    ap.add_argument("--grapheme", type=Path, required=True)
    ap.add_argument("--fixtures", type=Path, required=True)
    ap.add_argument("--fixture-hidden", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    keys = ("mfcc_dtw", "logmel_dtw", "attack", "voicing", "hidden_mean", "hidden_dtw", "dur_ratio")
    sets = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        split = "development" if k in e4.DEV else "evaluation"
        src = Source(next(args.cuts.glob(f"{k}*")) / "lead.wav", ann["start"] - 5.0,
                     args.grapheme / f"{k}-lead-music-fp32-hidden.npz")
        pos, neg, sus = real_pairs(ann)
        for name, pairs in (("repeat", pos), ("different", neg), ("sustain", sus)):
            for a, b in pairs:
                sets.setdefault((split, name), []).append(
                    compare(src.seg(a["songStart"], a["songEnd"]), src.seg(b["songStart"], b["songEnd"])))
        print(k, len(pos), len(neg), len(sus), file=sys.stderr)
    for d in sorted(args.fixtures.iterdir()):
        fx = json.loads((d / "fixture.json").read_text())
        sr = fx["sampleRate"]
        src = Source(d / "lead.wav", 0.0, args.fixture_hidden / f"{d.name}-lead.npz")
        ev = [e for e in fx["events"] if e["lane"] == "lead" and e["kind"] not in ("echo", "leak")]
        ev.sort(key=lambda e: e["start"])
        for a, b in zip(ev, ev[1:]):
            pa, pb = (a["start"] / sr, a["end"] / sr), (b["start"] / sr, b["end"] / sr)
            if a["group"] and a["group"] == b["group"]:
                name = "repeat"
            elif norm(a["text"]) != norm(b["text"]) and a["kind"] == b["kind"] == "word":
                name = "different"
            else:
                continue
            sets.setdefault(("fixture", name), []).append(compare(src.seg(*pa), src.seg(*pb)))
        for e in ev:
            if e["kind"] in ("vocalise", "unvoiced") and (e["end"] - e["start"]) / sr > 0.8:
                m = (e["start"] + e["end"]) / 2 / sr
                sets.setdefault(("fixture", "sustain"), []).append(compare(src.seg(e["start"] / sr, m), src.seg(m, e["end"] / sr)))
    report = {}
    for split in ("development", "evaluation", "fixture"):
        P, N, S = (sets.get((split, n), []) for n in ("repeat", "different", "sustain"))
        report[split] = {"n": {"repeat": len(P), "different": len(N), "sustain": len(S)},
                         "auc_repeat_vs_different": {k: auc(P, N, k) for k in keys},
                         "auc_repeat_vs_sustain": {k: auc(P, S, k) for k in keys}}
    args.out.write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
