"""E5 (K): phoneme-conditioned onset refinement on top of calibrated ASR timing.

For each word the first expected phone (eSpeak IPA of the word) selects a cue:
  fricative/affricate  steepest rise of high-band (4-12 kHz) over low-band (80-1000 Hz) energy
  plosive              steepest rise of broadband high-frequency energy (release burst)
  vowel/nasal/glide    no cue: the calibrated time is kept
Per class, the offset between cue and annotated onset and the minimum cue strength are
fitted on development excerpts only; the evaluation excerpts are then scored unchanged.
The cue is searched in a window around the calibrated onset; offsets are not changed.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np
import soundfile as sf
from scipy.ndimage import uniform_filter1d
from scipy.signal import stft

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

FRIC = set("szfvʃʒθðh")
PLOS = set("pbtdkɡg")
HOP = 0.002
WIN = (-0.10, 0.06)


def first_class(word):
    p = e5_score.ipa(e4.norm(word))
    if p.startswith(("tʃ", "dʒ")):
        return "affricate"
    if not p:
        return None
    c = p[0]
    return "fricative" if c in FRIC else "plosive" if c in PLOS else "other"


class Features:
    def __init__(self, path, origin):
        x, sr = sf.read(str(path), always_2d=True, dtype="float32")
        x = x.mean(1)
        hop = int(sr * HOP)
        f, t, Z = stft(x, sr, nperseg=int(sr * 0.008), noverlap=int(sr * 0.008) - hop)  # 8 ms window, 2 ms hop
        P = np.abs(Z) ** 2 + 1e-12
        self.t = t + origin
        hi = 10 * np.log10(P[(f >= 4000) & (f <= 12000)].sum(0))
        lo = 10 * np.log10(P[(f >= 80) & (f <= 1000)].sum(0))
        br = 10 * np.log10(P[f >= 2000].sum(0))
        self.ratio = uniform_filter1d(hi - lo, 5)
        self.burst = uniform_filter1d(br, 3)

    def cue(self, kind, t0):
        i0, i1 = np.searchsorted(self.t, [t0 + WIN[0], t0 + WIN[1]])
        if i1 - i0 < 5:
            return None, 0.0
        sig = self.ratio if kind in ("fricative", "affricate") else self.burst
        g = np.gradient(sig[i0:i1])
        k = int(np.argmax(g))
        j = i0 + k
        jump = float(sig[min(j + 5, len(sig) - 1)] - sig[max(j - 5, 0)])
        return float(self.t[j]), jump


def candidates(words, feats):
    out = []
    for w in words:
        kind = first_class(w["text"])
        if kind in ("fricative", "affricate", "plosive"):
            t, jump = feats.cue(kind, w["start"])
            out.append((kind, t, jump))
        else:
            out.append((kind, None, 0.0))
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--system", type=Path, required=True, help="system JSON to refine (e.g. lyric-corrected lead)")
    p.add_argument("--audio", type=Path, required=True, help="derived/e4 directory with padded lead cuts")
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    refs = {k: e4.reference(a) for k, a in anns.items()}
    system = json.loads(args.system.read_text())
    cand, feats = {}, {}
    for k in system:
        origin = anns[k]["start"] - e4.PAD
        feats[k] = Features(next(args.audio.glob(f"{k}*")) / "lead.wav", origin)
        cand[k] = candidates(system[k], feats[k])
    # fit per class on development only
    fit = {}
    for kind in ("fricative", "affricate", "plosive"):
        rows = []
        for k in e4.DEV:
            res = e5_score.score(system[k], refs[k])
            for i, j in res["pairs"]:
                c = cand[k][i]
                if c[0] == kind and c[1] is not None and res["classes"][j] in ("exact", "normalised"):
                    rows.append((refs[k][j]["start"] - c[1], c[2], refs[k][j]["start"] - system[k][i]["start"]))
        if len(rows) < 10:
            continue
        rows = np.array(rows)
        best = None
        for thr in (0, 5, 10, 15, 20, 25, 30):
            sel = rows[rows[:, 1] >= thr]
            if len(sel) < 8:
                continue
            off = float(np.median(sel[:, 0]))
            # gain in absolute onset error from moving those words
            gain = float(np.mean(np.abs(sel[:, 2])) - np.mean(np.abs(sel[:, 0] - off)))
            if best is None or gain > best["gain_s"]:
                best = {"threshold_db": thr, "offset_s": off, "gain_s": gain, "n": int(len(sel)), "n_class": int(len(rows))}
        if best and best["gain_s"] > 0:
            fit[kind] = best
    refined = {}
    for k in system:
        rows = []
        for w, c in zip(system[k], cand[k]):
            w = dict(w)
            f = fit.get(c[0])
            if f and c[1] is not None and c[2] >= f["threshold_db"]:
                new = c[1] + f["offset_s"]
                if new < w["end"] - 0.03:
                    w["start_before"], w["start"], w["cue"] = w["start"], new, c[0]
            rows.append(w)
        refined[k] = rows
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "K_phoneme_conditioned_onsets.json").write_text(json.dumps(refined))
    (args.out / "K_fit_development.json").write_text(json.dumps(fit, indent=1))
    print(json.dumps(fit, indent=1))


if __name__ == "__main__":
    main()
