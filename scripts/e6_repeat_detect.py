"""E6g: automatic repetition detection with music-model hidden states (E5's detector replaced only in
the comparison step), to test whether the strong evidence in e6_repeat_evidence survives automatic
segmentation.

Segmentation (lyric-free, lead stem):
  flux     E5's spectral-flux onsets (40-450 ms segments)
  hidden   peaks of hidden-state novelty (1 - cosine between frames 40 ms apart), 40-450 ms segments
Comparison: cosine DTW between the hidden-state sequences of consecutive segments (fp32 lead hidden
states from E5b, 20 ms frames).  A run of >= 2 consecutive similar segments, < 80 ms apart, is a
repetition candidate.  The threshold is chosen on development excerpts (only 01 contains repetition
runs) by runs found minus detections off reference; evaluation is scored once.
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import warnings

warnings.filterwarnings("ignore")
import librosa
import numpy as np
import soundfile as sf
from scipy.signal import find_peaks

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_repeat  # noqa: E402

SR = 16000


def hidden_segments(H, h0, hop):
    Hn = H / (np.linalg.norm(H, axis=1, keepdims=True) + 1e-9)
    nov = np.zeros(len(H))
    nov[2:] = 1 - (Hn[2:] * Hn[:-2]).sum(1)
    pk, _ = find_peaks(nov, distance=2, prominence=0.05)
    t = h0 + pk * hop
    return [(a, b) for a, b in zip(t, t[1:]) if 0.04 <= b - a <= 0.45]


def runs_from(segs, H, h0, hop, thr):
    def seq(a, b):
        i0, i1 = int((a - h0) / hop), int(np.ceil((b - h0) / hop))
        return H[max(0, i0):max(i1, i0 + 2)]
    sim = []
    for (a, b), (c, d) in zip(segs, segs[1:]):
        x, y = seq(a, b), seq(c, d)
        D, wp = librosa.sequence.dtw(X=x.T + 1e-6, Y=y.T + 1e-6, metric="cosine")
        sim.append(D[-1, -1] / len(wp) < thr and c - b < 0.08)
    runs, i = [], 0
    while i < len(sim):
        if sim[i]:
            j = i
            while j < len(sim) and sim[j]:
                j += 1
            runs.append({"start": segs[i][0], "end": segs[j][1], "count": j - i + 1})
            i = j
        else:
            i += 1
    return runs


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--cuts", type=Path, required=True)
    ap.add_argument("--grapheme", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    data = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        z = np.load(args.grapheme / f"{k}-lead-music-fp32-hidden.npz")
        m = json.loads(str(z["meta"]))
        H, h0, hop = z["hidden"].astype(np.float32), m["frame0_master_s"] + 0.01, m["frame_hop_s"]
        y, sr = sf.read(str(next(args.cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
        y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
        origin = ann["start"] - 5.0
        segs = {"flux": [(origin + a, origin + b) for a, b in e5_repeat.segments(y)],
                "hidden": hidden_segments(H, h0, hop)}
        long_words = [{"start": e["songStart"], "end": e["songEnd"]} for e in ann["events"] if e["songEnd"] - e["songStart"] > 0.8]
        data[k] = (ann, H, h0, hop, segs, e5_repeat.text_runs(ann), long_words)
    ov = lambda r, g: r["start"] < g["end"] + 0.05 and r["end"] > g["start"] - 0.05

    def evaluate(ids, seg, thr):
        tot = {"reference_runs": 0, "runs_found": 0, "detections": 0, "off_reference": 0, "on_sustained_words": 0}
        per = {}
        for k in ids:
            ann, H, h0, hop, segs, groups, longw = data[k]
            runs = [r for r in runs_from(segs[seg], H, h0, hop, thr) if ann["start"] <= r["start"] < ann["start"] + ann["duration"]]
            found = sum(any(ov(r, g) for r in runs) for g in groups)
            off = [r for r in runs if not any(ov(r, g) for g in groups)]
            sus = sum(any(ov(r, w) for w in longw) for r in off)
            per[k] = {"reference_runs": len(groups), "runs_found": found, "detections": len(runs), "off_reference": len(off),
                      "on_sustained_words": sus}
            for x in tot:
                tot[x] += per[k][x]
        return tot, per

    report = {}
    for seg in ("flux", "hidden"):
        best = None
        for thr in np.concatenate([np.arange(0.005, 0.05, 0.005), np.arange(0.05, 0.6, 0.025)]):
            t, _ = evaluate(e4.DEV, seg, thr)
            score = t["runs_found"] - t["off_reference"]
            if best is None or score > best[0]:
                best = (score, float(thr), t)
        thr = best[1]
        dev, dper = evaluate(e4.DEV, seg, thr)
        ev, eper = evaluate(e4.HELD, seg, thr)
        report[seg] = {"threshold_dev": thr, "development": dev, "evaluation": ev, "per_excerpt": {**dper, **eper}}
        print(seg, thr, "dev", dev, "eval", ev)
    args.out.write_text(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
