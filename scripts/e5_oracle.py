"""E5: oracle evidence audit.

For every annotated occurrence, and for each evidence stream (IPA phones, music-model
characters, speech-model characters; master, lead, backing), measure inside the annotated
interval (±100 ms):
  free    best unconstrained frame path (sum of per-frame maxima)
  null    best path using only blank / word-separator ("nothing lexical here")
  forced  best CTC path that spells the *correct* word (oracle: uses the annotation text)
  wrong   the same for the baseline's wrong word, where the baseline misheard it
Derived:
  greedy_hit  the model's own greedy decode of the interval already contains the word
  support     (forced - null) per expected token
  rank        how many of up to 20 distractor words (other annotated words of the same excerpt,
              similar token length) explain the interval at least as well as the correct word;
              rank 0 = the correct spelling wins.  This is the control: "support" alone is high for
              almost any word wherever someone is singing.
  beats_wrong forced > wrong (the evidence contradicts the baseline's mishearing)
Each occurrence is then: decoded (greedy hit), supported-but-not-decoded, or no evidence.
This separates decoder rejection from missing acoustic evidence.  It uses annotation text
only to ask the question; nothing here is a recogniser.
"""

import argparse
import glob
import json
from pathlib import Path
import re
import sys
import unicodedata

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

PAD = 0.1


def chars_for(text, labels, upper):
    t = unicodedata.normalize("NFKC", text).lower()
    t = re.sub(r"[^\w']", "", t).strip("'")
    if upper:
        t = t.upper()
    idx = {l: i for i, l in enumerate(labels) if l is not None}
    return [idx[c] for c in t if c in idx]


def forced(lp, seq, bg):
    """Best CTC path spelling seq, with background (blank/separator) allowed around and between."""
    T = len(lp)
    if not seq or T == 0:
        return -np.inf
    S = 2 * len(seq) + 1
    lab = np.full(S, -1)
    lab[1::2] = seq
    isbg = lab == -1
    col = np.where(isbg, 0, lab)
    skip = np.zeros(S, bool)
    skip[2:] = (~isbg[2:]) & (lab[2:] != lab[:-2])
    E = np.where(isbg[None, :], bg[:, None], lp[:, col])
    neg = -1e9
    a = np.full(S, neg)
    a[0], a[1] = E[0, 0], E[0, 1]
    for t in range(1, T):
        s1 = np.concatenate(([neg], a[:-1]))
        s2 = np.concatenate(([neg, neg], a[:-2]))
        a = np.maximum(np.maximum(a, s1), np.where(skip, s2, neg)) + E[t]
    return float(max(a[S - 1], a[S - 2]))


class Stream:
    def __init__(self, name, lp, t0, hop, labels, blank, sep, kind):
        self.name, self.lp, self.t0, self.hop = name, lp.astype(np.float32), t0, hop
        self.labels, self.blank, self.sep, self.kind = labels, blank, sep, kind
        bgcols = [blank] + ([sep] if sep is not None else [])
        self.bg = self.lp[:, bgcols].max(1)

    def window(self, s, e):
        a = max(0, int((s - PAD - self.t0) / self.hop))
        b = min(len(self.lp), int((e + PAD - self.t0) / self.hop) + 1)
        return a, b

    def seq(self, text):
        if self.kind == "ipa":
            ph = e5_score.ipa(e4.norm(text))
            idx = {l: i for i, l in enumerate(self.labels)}
            out, i = [], 0
            while i < len(ph):  # longest-match tokenisation into the model's phone labels
                for L in (3, 2, 1):
                    if ph[i:i + L] in idx:
                        out.append(idx[ph[i:i + L]]); i += L
                        break
                else:
                    i += 1
            return out
        return chars_for(text, self.labels, self.kind == "speech")

    def greedy_text(self, a, b):
        ids = self.lp[a:b].argmax(1)
        out, prev = [], -1
        for i in ids:
            if i != prev and i != self.blank:
                out.append(" " if i == self.sep else (self.labels[i] or ""))
            prev = i
        return "".join(out)

    def measure(self, s, e, text, wrong=None, distractors=()):
        a, b = self.window(s, e)
        lp, bg = self.lp[a:b], self.bg[a:b]
        seq = self.seq(text)
        if not seq or b - a < 2:
            return None
        free = float(lp.max(1).sum())
        null = float(bg.sum())
        f = float(forced(lp, seq, bg))
        g = self.greedy_text(a, b)
        if self.kind == "ipa":
            target = "".join(self.labels[i] for i in seq)
            hit = target in g.replace(" ", "")
        else:
            target = "".join(self.labels[i] for i in seq).lower()
            # whole decoded word, or (for words of 4+ characters only) a run inside a merged decode
            hit = target in re.sub(r"[^\w']", " ", g.lower()).split() or (
                len(target) >= 4 and target in g.lower().replace(" ", ""))
        per = (f - null) / len(seq)
        dper = []
        for d in distractors:
            ds = self.seq(d)
            if ds and abs(len(ds) - len(seq)) <= 1:
                dper.append((forced(lp, ds, bg) - null) / len(ds))
        rank = int(sum(1 for v in dper if v >= per))
        out = {"free": free, "null": null, "forced": f, "n": len(seq), "frames": b - a,
               "rank": rank, "n_distractors": len(dper),
               "support": (f - null) / len(seq), "cost": (free - f) / (b - a), "greedy_hit": bool(hit)}
        if wrong:
            ws = self.seq(wrong)
            if ws:
                out["beats_wrong"] = bool(f > forced(lp, ws, bg))
        return out


def load_streams(k, ipa_dir, gra_dir):
    streams = []
    for src in ("master", "lead", "backing"):
        p = ipa_dir / f"{k}-{src}.json"
        if p.exists():
            d = json.loads(p.read_text())
            V = len(d["labels"])
            lp = np.asarray(d["logProbabilities"], dtype=np.float32).reshape(-1, V)
            origin = json.loads((Path(str(ipa_dir).replace("evidence", "align")) / k / "context.json").read_text())["origin"]
            streams.append(Stream(f"ipa/{src}", lp, origin + d["firstFrameSample"] / d["sampleRate"],
                                  d["frameHop"] / d["sampleRate"], d["labels"], d["blankIndex"], None, "ipa"))
        for model in ("music-fp16", "speech-fp32"):
            q = gra_dir / f"{k}-{src}-{model}.npz"
            if q.exists():
                z = np.load(q, allow_pickle=False)
                m = json.loads(str(z["meta"]))
                streams.append(Stream(f"{model.split('-')[0]}/{src}", z["logprobs"], m["frame0_master_s"] + 0.01,
                                      m["frame_hop_s"], m["labels"], m["blank"], m["separator"], m["model"]))
    return streams


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--baseline", type=Path, required=True, help="system JSON scored as the baseline (L)")
    p.add_argument("--ipa", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    base = json.loads(args.baseline.read_text())
    rows = []
    for k in sorted(anns):
        ref = e4.reference(anns[k])
        res = e5_score.score(base[k], ref)
        heard = {j: base[k][i]["text"] for i, j in res["pairs"]}
        streams = load_streams(k, args.ipa, args.grapheme)
        pool = sorted({x["text"] for x in ref if e4.norm(x["text"])}, key=e4.norm)
        rng = np.random.default_rng(int(k))
        for j, r in enumerate(ref):
            cand = [t for t in pool if e4.norm(t) != e4.norm(r["text"])]
            distract = [cand[i] for i in rng.permutation(len(cand))[:20]]
            cls = res["classes"][j]
            row = {"excerpt": k, "text": r["text"], "start": r["start"], "end": r["end"], "class": cls,
                   "kind": r["kind"], "added": not r["prefilled"], "sources": sorted(r["sources"]),
                   "heard": heard.get(j)}
            for s in streams:
                m = s.measure(r["start"], r["end"], r["text"], heard.get(j) if cls == "similar" else None, distract)
                if m:
                    row[s.name] = m
            rows.append(row)
        print(k, len(ref), file=sys.stderr)
    # thresholds from development words the baseline got right
    names = sorted({n for r in rows for n in r if "/" in n})
    thr = {}
    for n in names:
        v = [r[n]["support"] for r in rows if n in r and r["excerpt"] in e4.DEV and r["class"] in ("exact", "normalised")]
        thr[n] = float(np.percentile(v, 10)) if v else None
    summary = {}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        for group in ("missing", "similar", "correct", "added-missing", "backing-only-missing", "partial/repeat"):
            sel = [r for r in rows if r["excerpt"] in ids and (
                (group == "missing" and r["class"] == "missing") or
                (group == "similar" and r["class"] == "similar") or
                (group == "correct" and r["class"] in ("exact", "normalised")) or
                (group == "added-missing" and r["added"] and r["class"] == "missing") or
                (group == "backing-only-missing" and "lead" not in r["sources"] and "both" not in r["sources"]
                 and r["class"] == "missing") or
                (group == "partial/repeat" and r["kind"] in ("partial", "repeat")))]
            for n in names:
                v = [r[n] for r in sel if n in r]
                if not v:
                    continue
                dec = sum(1 for m in v if m["greedy_hit"])
                # evidence: the correct spelling explains the interval better than every distractor of similar
                # length (chance level about 1 / (distractors + 1))
                sup = sum(1 for m in v if not m["greedy_hit"] and m["n_distractors"] >= 5 and m["rank"] == 0)
                bw = [m["beats_wrong"] for m in v if "beats_wrong" in m]
                summary.setdefault(split, {}).setdefault(group, {})[n] = {
                    "n": len(v), "decoded": dec,
                    "top1_any": sum(1 for m in v if m["n_distractors"] >= 5 and m["rank"] == 0),
                    "chance_top1": float(np.mean([1 / (m["n_distractors"] + 1) for m in v if m["n_distractors"] >= 5] or [0])), "supported_not_decoded": sup, "no_evidence": len(v) - dec - sup,
                    "beats_wrong": [sum(bw), len(bw)] if bw else None}
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "oracle-rows.json").write_text(json.dumps(rows, ensure_ascii=False))
    (args.out / "oracle-summary.json").write_text(json.dumps({"thresholds_dev": thr, "summary": summary}, indent=1))
    for split, groups in summary.items():
        print(f"\n== {split}")
        for g, by in groups.items():
            print(f" {g}")
            for n, v in by.items():
                bw = f" beats-wrong {v['beats_wrong'][0]}/{v['beats_wrong'][1]}" if v["beats_wrong"] else ""
                print(f"   {n:16} n={v['n']:4}  decoded {v['decoded']:4}  evidence {v['supported_not_decoded']:4}"
                      f"  none {v['no_evidence']:4}   top1 {v['top1_any']:4} (chance {v['chance_top1']:.2f}){bw}")


if __name__ == "__main__":
    main()
