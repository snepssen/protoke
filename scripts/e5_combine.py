"""E5 combined configuration M2: keep L's words; move a word's timing only where an independent
recogniser corroborates it.

  retime  an L word takes the calibrated timing of an overlapping music-model greedy word with the
          same normalised text (two recognisers agree on the word; the CTC model's onsets are the
          better-calibrated ones on development).  Otherwise L's timing is kept.
  insert  plus R's insertion rule (music-model words where L has none, confidence >= 0.7).
No new parameters: the music model's onset/offset calibration and the insertion threshold are the
development-fitted values from e5_recover (R_fit_development.json).
Disclosure: M2 was defined after the E5b evaluation table (which includes the music model alone)
had been printed; its motivation is also visible on development (419 vs 446).
"""

import argparse
import glob
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_recover  # noqa: E402


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--L", type=Path, required=True)
    p.add_argument("--fit", type=Path, required=True)
    p.add_argument("--stream", default="master-music-fp16")
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    fit = json.loads(args.fit.read_text())[f"{args.stream}/insert"]
    on, off, mc = fit["shift_s"], fit["end_shift_s"], fit["min_conf"]
    L = json.loads(args.L.read_text())
    out = {"retime": {}, "retime+insert": {}, "onset+insert": {}}
    stats = {}
    for k, ann in anns.items():
        G = [dict(w, start=w["start"] + on, end=w["end"] + off)
             for w in e5_recover.greedy_words(args.grapheme / f"{k}-{args.stream}.npz")
             if w["end"] > ann["start"] and w["start"] < ann["start"] + ann["duration"]]
        moved, words, used = 0, [], set()
        for w in L[k]:
            best = None
            for i, g in enumerate(G):
                if i not in used and e4.norm(g["text"]) == e4.norm(w["text"]) and e4.overlap(g, w) > 0:
                    if best is None or e4.overlap(g, w) > e4.overlap(G[best], w):
                        best = i
            if best is not None:
                used.add(best)
                words.append(dict(w, start=G[best]["start"], end=G[best]["end"], timing="music-ctc", asr_start=w["start"]))
                moved += 1
            else:
                words.append(dict(w))
        out["retime"][k] = words
        # variant (defined after the first M2 evaluation table, disclosed): take only the onset from the
        # CTC model and keep L's offset, since the model card says CTC word ends are not reliable
        ow = []
        for w, w0 in zip(words, L[k]):
            ow.append(dict(w, end=max(w0["end"], w["start"] + 0.04)) if "asr_start" in w else dict(w))
        ins = [dict(g, role="grapheme-insert") for g in G
               if g["conf"] >= mc and not any(e4.overlap(g, w) > 0 for w in L[k])]
        out["retime+insert"][k] = sorted(words + ins, key=lambda w: w["start"])
        out["onset+insert"][k] = sorted(ow + ins, key=lambda w: w["start"])
        stats[k] = {"L_words": len(L[k]), "retimed": moved, "inserted": len(ins)}
        print(k, stats[k], file=sys.stderr)
    for name, d in out.items():
        (args.out / f"M2_{name}_{args.stream}.json").write_text(json.dumps(d))
    (args.out / f"M2_stats_{args.stream}.json").write_text(json.dumps(stats, indent=1))


if __name__ == "__main__":
    main()
