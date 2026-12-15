"""E5b item 7: does the music model's filler/separator token swallow non-lyric vocal events?

For annotated events grouped by kind (word, partial, repeat, vocalise) and by whether the
annotator added them, measure inside each event (frames fully inside its interval):
  share of frames whose top token is the separator/filler '|', blank, or a character
  whether greedy decoding emits any character inside the event
  mean probability mass on '|' and on characters
Compared across sources (master, lead, backing) and against the IPA model's blank share.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

KINDS = ("word", "partial", "repeat", "vocalise")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    acc = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        for src in ("master", "lead", "backing"):
            for model in ("music-fp16", "speech-fp32"):
                q = args.grapheme / f"{k}-{src}-{model}.npz"
                if not q.exists():
                    continue
                z = np.load(q, allow_pickle=False)
                m = json.loads(str(z["meta"]))
                lp = z["logprobs"].astype(np.float32)
                P = np.exp(lp)
                top = lp.argmax(1)
                blank, sep = m["blank"], m["separator"]
                for e in ann["events"]:
                    lane = "lead" if e["source"] in ("lead", "both") else "backing"
                    if e["kind"] not in KINDS:
                        continue
                    a = int(np.ceil((e["songStart"] - m["frame0_master_s"]) / m["frame_hop_s"]))
                    b = int((e["songEnd"] - m["frame0_master_s"]) / m["frame_hop_s"])
                    if b <= a or a < 0 or b > len(lp):
                        continue
                    t = top[a:b]
                    key = (model, src, lane, e["kind"], "added" if not e.get("prefilled") else "prefilled")
                    r = acc.setdefault(key, {"n": 0, "filler": 0.0, "blank": 0.0, "char": 0.0, "emits": 0,
                                             "p_filler": 0.0, "p_char": 0.0})
                    r["n"] += 1
                    r["filler"] += float(np.mean(t == sep))
                    r["blank"] += float(np.mean(t == blank))
                    r["char"] += float(np.mean((t != sep) & (t != blank)))
                    r["emits"] += int(np.any((t != sep) & (t != blank)))
                    r["p_filler"] += float(P[a:b, sep].mean())
                    r["p_char"] += float(1 - P[a:b, sep].mean() - P[a:b, blank].mean())
    rows = []
    for key, r in sorted(acc.items()):
        n = r["n"]
        rows.append({"model": key[0], "source": key[1], "lane": key[2], "kind": key[3], "origin": key[4], "n": n,
                     "top_filler": r["filler"] / n, "top_blank": r["blank"] / n, "top_char": r["char"] / n,
                     "emits_char": r["emits"] / n, "mass_filler": r["p_filler"] / n, "mass_char": r["p_char"] / n})
    args.out.write_text(json.dumps(rows, indent=1))
    print(f"{'model':12} {'src':8} {'lane':8} {'kind':9} {'origin':9} {'n':>4} {'filler':>6} {'blank':>6} {'char':>6} {'emits':>6}")
    for r in rows:
        if r["lane"] == "lead" or r["source"] == "backing":
            print(f"{r['model']:12} {r['source']:8} {r['lane']:8} {r['kind']:9} {r['origin']:9} {r['n']:4} "
                  f"{r['top_filler']:6.2f} {r['top_blank']:6.2f} {r['top_char']:6.2f} {r['emits_char']:6.2f}")


if __name__ == "__main__":
    main()
