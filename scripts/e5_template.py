"""E5e: within-song acoustic templates, independent of decoded characters.

1. Templates: words of L (lyric-corrected lead ASR, -77 ms) that are independently supported:
   the word is in the excerpt's written lyrics AND the music model's greedy decode of the same
   interval contains the same word (two different recognisers agree).
2. Representation (compared): the music model's last hidden state (1024-d, 50 Hz, fp32 export)
   or log-mel frames (40 bins, 100 Hz).  Each template is its frame sequence over the word.
3. Targets: gaps of >= 0.3 s between L words where the lead stem is active (same trigger as E5f).
4. Subsequence DTW (cosine) of every template against every target; a template never matches a
   target that overlaps its own interval.  The best match below a distance threshold is inserted
   as the template's word.  L timings are never moved.
The threshold is fitted on development excerpts; evaluation is reported once with it.
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import warnings

import librosa
import numpy as np
import soundfile as sf

warnings.filterwarnings("ignore")
sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_recover  # noqa: E402
import e5_score  # noqa: E402
import e5_slow  # noqa: E402


def unit(X):
    return X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-9)


class Feats:
    def __init__(self, kind, k, grapheme, cuts):
        if kind == "hidden":
            z = np.load(grapheme / f"{k}-lead-music-fp32-hidden.npz", allow_pickle=False)
            m = json.loads(str(z["meta"]))
            self.X, self.t0, self.hop = unit(z["hidden"].astype(np.float32)), m["frame0_master_s"] + 0.01, 0.02
        else:
            y, sr = sf.read(str(next(cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
            y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=16000)
            M = librosa.power_to_db(librosa.feature.melspectrogram(y=y, sr=16000, n_fft=512, hop_length=160,
                                                                   n_mels=40) + 1e-10).T
            self.X, self.t0, self.hop = unit(M - M.mean(1, keepdims=True)), None, 0.01

    def span(self, s, e):
        a = max(0, int((s - self.t0) / self.hop))
        return self.X[a:max(a + 2, int((e - self.t0) / self.hop))]


def candidates(k, ann, L, G, lyr, feats, audio):
    origin = ann["start"] - 5.0
    if feats.t0 is None:
        feats.t0 = origin
    temps = []
    for w in L:
        n = e4.norm(w["text"])
        if n in lyr and any(e4.norm(g["text"]) == n and e4.overlap(g, w) > 0 for g in G):
            temps.append(w)
    gaps = e5_slow.regions(L, audio, origin, "gap")
    out = []
    for s, e in gaps:
        T = feats.span(s, e)
        if len(T) < 4:
            continue
        best = None
        for w in temps:
            if w["end"] > s - 0.5 and w["start"] < e + 0.5:
                continue  # never use the target region (or its edge) as its own reference
            Q = feats.span(w["start"], w["end"])
            if len(Q) < 3 or len(Q) > len(T):
                continue
            C = 1 - Q @ T.T
            D, wp = librosa.sequence.dtw(C=C, subseq=True)
            j = int(np.argmin(D[-1]))
            cost = float(D[-1, j] / len(Q))
            path = wp[wp[:, 0] == 0]
            j0 = int(path[:, 1].min()) if len(path) else max(0, j - len(Q))
            if best is None or cost < best[0]:
                best = (cost, w["text"], s + j0 * feats.hop, s + (j + 1) * feats.hop)
        if best:
            out.append({"text": best[1], "start": best[2], "end": best[3], "cost": best[0], "role": "template"})
    return out, len(temps)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--align", type=Path, required=True)
    p.add_argument("--cuts", type=Path, required=True)
    p.add_argument("--L", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    refs = {k: e4.reference(a) for k, a in anns.items()}
    L = json.loads(args.L.read_text())
    report = {}
    for kind in ("hidden", "logmel"):
        cands, ntemp = {}, {}
        for k in sorted(anns):
            x, sr = sf.read(str(next(args.cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
            audio = librosa.resample(x.mean(1), orig_sr=sr, target_sr=16000)
            G = e5_recover.greedy_words(args.grapheme / f"{k}-lead-music-fp16.npz")
            lyr = e5_recover.lyric_vocab(args.align / k)
            cands[k], ntemp[k] = candidates(k, anns[k], L[k], G, lyr, Feats(kind, k, args.grapheme, args.cuts), audio)
        build = lambda k, thr: sorted(L[k] + [c for c in cands[k] if c["cost"] <= thr], key=lambda w: w["start"])
        base = sum(e5_score.score(L[k], refs[k])["word_fix_100"] for k in e4.DEV)
        grid = sorted({round(c["cost"], 3) for k in e4.DEV for c in cands[k]}) or [0.0]
        best = min(((sum(e5_score.score(build(k, t), refs[k])["word_fix_100"] for k in e4.DEV), t) for t in [-1.0] + grid))
        sysd = {k: build(k, best[1]) for k in anns}
        (args.out / f"I_template_{kind}.json").write_text(json.dumps(sysd))
        # how many inserted candidates land on an annotated word with the same text (any split)
        right = {}
        for k in anns:
            ins = [c for c in cands[k] if c["cost"] <= best[1]]
            r = e5_score.score(ins, refs[k]) if ins else {"pairs": [], "classes": []}
            right[k] = [len(ins), sum(1 for i, j in r["pairs"] if r["classes"][j] in ("exact", "normalised"))]
        report[kind] = {"templates": ntemp, "targets": {k: len(v) for k, v in cands.items()},
                        "threshold_dev": best[1], "dev_fixes": best[0], "dev_fixes_L": base,
                        "inserted_and_correct": right}
        print(kind, json.dumps(report[kind]), file=sys.stderr)
    (args.out / "I_fit_development.json").write_text(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
