"""E7f: simultaneous backing counter-lines, where the lead is singing at the same time.

E6's rule only admits backing words where the lead is silent.  Here the question for each backing
candidate (E6 candidates: backing-stem greedy words with E6 labels) is whether the lead stem's *own*
evidence also spells that word:
  sup_b   per-character CTC support (forced minus blank-only path) of the word in the backing stem
  sup_l   the same word's support in the lead stem's music-model posteriors over the same interval
  lead_alt  the lead stem decodes some other word there (its greedy text differs)
  xcorr   peak normalised waveform cross-correlation within +/-30 ms (time-local, lag tolerant)
A leaked or doubled word is supported in both stems (sup_l close to sup_b); a counter-line word is
supported in the backing and not in the lead.  Rule: insert when not already in the timeline,
sup_b - sup_l >= tau.  tau is chosen on development.  (A first version also required lead_alt; on
development it blocked every counter-line, because the lead decodes nothing there, so it was dropped
before evaluation; that run is kept as backing-e7-report-with-lead-alt.json.)
Limitation stated up front: all 21 independent candidates (8 of them with the lead active) are in one
development song (02); evaluation has none, so nothing here is confirmed outside the data it was fitted on.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np
import soundfile as sf
import librosa

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_oracle as O  # noqa: E402
import e5_score  # noqa: E402


def stream(path, name):
    z = np.load(path, allow_pickle=False)
    m = json.loads(str(z["meta"]))
    return O.Stream(name, z["logprobs"], m["frame0_master_s"] + 0.01, m["frame_hop_s"], m["labels"], m["blank"], m["separator"], "music")


def support(st, a, b, text):
    i0, i1 = st.window(a + 0.066, b - 0.06)  # undo the timing calibration applied to candidates
    lp, bg = st.lp[i0:i1], st.bg[i0:i1]
    seq = st.seq(text)
    if not seq or i1 - i0 < 2:
        return None, ""
    return (O.forced(lp, seq, bg) - float(bg.sum())) / len(seq), st.greedy_text(i0, i1)


def xcorr(x, y):
    if len(x) < 64 or x.std() == 0 or y.std() == 0:
        return 0.0
    x, y = (x - x.mean()) / x.std(), (y - y.mean()) / y.std()
    best = 0.0
    for lag in range(-480, 481, 16):  # +/-30 ms at 16 kHz
        if lag >= 0:
            c = np.dot(x[lag:], y[:len(y) - lag]) / (len(x) - lag)
        else:
            c = np.dot(x[:lag], y[-lag:]) / (len(x) + lag)
        best = max(best, float(c))
    return best


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "cuts", "grapheme", "candidates", "timeline", "out"):
        ap.add_argument(f"--{x}", type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    C = json.loads(args.candidates.read_text())
    W = json.loads(args.timeline.read_text())
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text()) for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    rows = {}
    for k in sorted(C):
        sl = stream(args.grapheme / f"{k}-lead-music-fp16.npz", "lead")
        sb = stream(args.grapheme / f"{k}-backing-music-fp16.npz", "backing")
        cut = next(args.cuts.glob(f"{k}*"))
        origin = anns[k]["start"] - 5.0
        yl = librosa.resample(sf.read(str(cut / "lead.wav"), dtype="float32", always_2d=True)[0].mean(1), orig_sr=48000, target_sr=16000) \
            if sf.info(str(cut / "lead.wav")).samplerate == 48000 else None
        if yl is None:
            x, sr = sf.read(str(cut / "lead.wav"), dtype="float32", always_2d=True)
            yl = librosa.resample(x.mean(1), orig_sr=sr, target_sr=16000)
        x, sr = sf.read(str(cut / "backing.wav"), dtype="float32", always_2d=True)
        yb = librosa.resample(x.mean(1), orig_sr=sr, target_sr=16000)
        out = []
        for r in C[k]:
            b_s, b_g = support(sb, r["start"], r["end"], r["text"])
            l_s, l_g = support(sl, r["start"], r["end"], r["text"])
            if b_s is None or l_s is None:
                continue
            i0, i1 = int((r["start"] - origin) * 16000), int((r["end"] - origin) * 16000)
            lead_words = set(e4.norm(w) for w in l_g.split())
            out.append(dict(r, sup_b=b_s, sup_l=l_s, lead_text=l_g.strip(), lead_alt=bool(lead_words) and e4.norm(r["text"]) not in lead_words,
                            xc=xcorr(yl[i0:i1], yb[i0:i1]), lead_active=r["x"][4] > 0.5, in_timeline=any(
                                e4.norm(w["text"]) == e4.norm(r["text"]) and w["start"] < r["end"] and w["end"] > r["start"] for w in W[k])))
        rows[k] = out

    def system(k, tau, need_alt=False):
        add = [dict(text=r["text"], start=r["start"], end=r["end"], source="backing", timing="backing-counterline")
               for r in rows[k] if not r["in_timeline"] and r["sup_b"] - r["sup_l"] >= tau and (r["lead_alt"] or not need_alt)]
        return sorted(W[k] + add, key=lambda w: w["start"])

    def tot(ids, tau, need_alt=False):
        t = {"word_fix_100": 0, "word_fix_200": 0, "occurrence_fix": 0, "duplicate": 0, "insertion": 0, "backing_only_found": 0, "backing_only": 0}
        for k in ids:
            ref = e4.reference(anns[k])
            s = e5_score.score(system(k, tau, need_alt) if tau is not None else W[k], ref)
            for x in ("word_fix_100", "word_fix_200", "occurrence_fix", "duplicate", "insertion"):
                t[x] += s[x]
            found = {j for j, c in s["classes"].items() if c in ("exact", "normalised")}
            bo = [j for j, r in enumerate(ref) if not ({"lead", "both"} & r["sources"])]
            t["backing_only"] += len(bo)
            t["backing_only_found"] += sum(j in found for j in bo)
        return t

    grid = (0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 10.0)
    fit = {tau: tot(e4.DEV, tau) for tau in grid}
    best = min(grid, key=lambda t: (fit[t]["word_fix_100"], fit[t]["occurrence_fix"], -t))
    sep = {}
    for lab in ("independent", "duplicate", "spurious"):
        rs = [r for k in rows for r in rows[k] if r["label"] == lab]
        sep[lab] = {"n": len(rs), "diff_median": float(np.median([r["sup_b"] - r["sup_l"] for r in rs])) if rs else None,
                    "lead_alt": float(np.mean([r["lead_alt"] for r in rs])) if rs else None,
                    "xcorr_median": float(np.median([r["xc"] for r in rs])) if rs else None,
                    "kept_at_tau": sum((not r["in_timeline"]) and r["sup_b"] - r["sup_l"] >= best for r in rs),
                    "kept_lead_active": sum((not r["in_timeline"]) and r["sup_b"] - r["sup_l"] >= best and r["lead_active"] for r in rs),
                    "lead_active": sum(r["lead_active"] for r in rs)}
    rep = {"tau": best, "separation": sep, "grid_dev": {str(t): fit[t] for t in grid},
           "development": {"E6": tot(e4.DEV, None), "E7f": fit[best]}, "evaluation": {"E6": tot(e4.HELD, None), "E7f": tot(e4.HELD, best)}}
    (args.out / "backing-e7-report.json").write_text(json.dumps(rep, indent=1, default=float))
    (args.out / "backing-e7-rows.json").write_text(json.dumps(rows, indent=1, default=float))
    (args.out / "E7f_timeline.json").write_text(json.dumps({k: system(k, best) for k in rows}, indent=1, default=float))
    print(json.dumps(rep, indent=1, default=float))


if __name__ == "__main__":
    main()
