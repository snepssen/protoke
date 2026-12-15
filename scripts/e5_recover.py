"""E5b: grapheme systems and grapheme-assisted recovery on top of calibrated Parakeet.

Systems written for e5_baseline.py (all fitting on development excerpts only):
  G greedy <model>/<source>       greedy CTC words of each grapheme stream, onset bias fitted on dev
  R insert <model>/<source>       L (lyric-corrected lead ASR, −77 ms) plus greedy grapheme words that
                                  fall where L has no word; minimum confidence fitted on dev
  R correct <model>/<source>      L with a word's spelling replaced when an overlapping grapheme word
                                  disagrees with it and matches a written word of the excerpt (lyric context)
  R both                          insert + correct
Existing L timings are never moved.  Confidence of a greedy word = mean max-probability of its
character frames.
"""

import argparse
import difflib
import glob
import json
from pathlib import Path
import re
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402


def greedy_words(npz):
    z = np.load(npz, allow_pickle=False)
    m = json.loads(str(z["meta"]))
    lp = z["logprobs"].astype(np.float32)
    labels, blank, sep = m["labels"], m["blank"], m["separator"]
    ids = lp.argmax(1)
    conf = np.exp(lp.max(1))
    hop, t0 = m["frame_hop_s"], m["frame0_master_s"]
    words, cur, frames, prev = [], "", [], -1
    def flush(t):
        if cur.strip("'"):
            words.append({"text": cur.lower(), "start": t0 + frames[0] * hop, "end": t0 + (frames[-1] + 1) * hop,
                          "conf": float(np.mean(conf[frames])), "source": m["source"]})
    for t, i in enumerate(ids):
        if i == sep and prev != sep:
            flush(t); cur, frames = "", []
        elif i != blank and i != sep:
            if i != prev:
                cur += labels[i]
            frames.append(t)
        prev = i
    flush(len(ids))
    return words


def lyric_vocab(case):
    return {e4.norm(w["text"]) for w in json.loads((case / "words.json").read_text())}


def build(L, G, lyr, min_conf, shift, mode):
    out = [dict(w) for w in L]
    if mode in ("correct", "both"):
        for w in out:
            if e4.norm(w["text"]) in lyr:
                continue
            cover = max(G, key=lambda g: e4.overlap(g, w), default=None)
            if cover and e4.overlap(cover, w) > 0.5 * (w["end"] - w["start"]) and cover["conf"] >= min_conf:
                g = e4.norm(cover["text"])
                if g in lyr and g != e4.norm(w["text"]):
                    w["heard"], w["text"] = w["text"], cover["text"]
    if mode in ("insert", "both"):
        for g in G:
            gs = dict(g, start=g["start"] + shift, end=g["end"] + shift)
            if g["conf"] >= min_conf and not any(e4.overlap(gs, w) > 0 for w in L):
                out.append(dict(gs, role="grapheme-insert"))
    return sorted(out, key=lambda w: w["start"])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--align", type=Path, required=True)
    p.add_argument("--L", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    refs = {k: e4.reference(a) for k, a in anns.items()}
    L = json.loads(args.L.read_text())
    streams = sorted({re.sub(r"^\d\d-", "", Path(f).stem) for f in glob.glob(str(args.grapheme / "0*-*.npz"))
                      if "hidden" not in f})
    fit = {}
    for st in streams:
        # same window rule as E4 observations: keep words overlapping the annotated excerpt
        G = {k: [w for w in greedy_words(args.grapheme / f"{k}-{st}.npz")
                 if w["end"] > anns[k]["start"] and w["start"] < anns[k]["start"] + anns[k]["duration"]]
             for k in anns}
        # onset bias on dev
        # CTC character frames are peaky: calibrate onset and offset separately on development
        d, de = [], []
        for k in e4.DEV:
            r = e5_score.score(G[k], refs[k])
            for i, j in r["pairs"]:
                if r["classes"][j] in ("exact", "normalised"):
                    d.append(refs[k][j]["start"] - G[k][i]["start"])
                    de.append(refs[k][j]["end"] - G[k][i]["end"])
        shift = float(np.median(d)) if d else 0.0
        eshift = float(np.median(de)) if de else 0.0
        G = {k: [dict(w, end=w["end"] + eshift - shift) for w in G[k]] for k in G}
        Gs = {k: [dict(w, start=w["start"] + shift, end=w["end"] + shift) for w in G[k]] for k in G}
        (args.out / f"G_greedy_{st}.json").write_text(json.dumps(Gs))
        for mode in ("insert", "correct", "both"):
            best = None
            for mc in (0.5, 0.6, 0.7, 0.8, 0.9):
                fixes = sum(e5_score.score(build(L[k], G[k], lyric_vocab(args.align / k), mc, shift, mode),
                                           refs[k])["word_fix_100"] for k in e4.DEV)
                if best is None or fixes < best[1]:
                    best = (mc, fixes)
            base = sum(e5_score.score(L[k], refs[k])["word_fix_100"] for k in e4.DEV)
            fit[f"{st}/{mode}"] = {"min_conf": best[0], "dev_fixes": best[1], "dev_fixes_L": base, "shift_s": shift,
                                   "end_shift_s": eshift}
            sysd = {k: build(L[k], G[k], lyric_vocab(args.align / k), best[0], shift, mode) for k in anns}
            (args.out / f"R_{mode}_{st}.json").write_text(json.dumps(sysd))
        print(st, {m: fit[f"{st}/{m}"] for m in ("insert", "correct", "both")}, file=sys.stderr)
    (args.out / "R_fit_development.json").write_text(json.dumps(fit, indent=1))


if __name__ == "__main__":
    main()
