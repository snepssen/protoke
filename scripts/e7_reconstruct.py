"""E7b: lyric-prior reconstruction between anchors.

1. Anchors: the frozen E6 word timeline (lead words) is aligned monotonically to the written lyrics
   (Needleman-Wunsch, match = same normalised word).  A timeline word is an anchor only if its
   neighbour on at least one side is also matched in sequence (context), so an isolated common word
   ("the") cannot pin the alignment by itself.
2. For each pair of consecutive anchors, the written words between them that the timeline lacks are
   the hypothesis.  Only the parts of the interval not already covered by timeline words are searched.
3. The missing sequence is CTC-aligned (Viterbi with back-trace) on the music-model character
   posteriors of the master, inside the uncovered interval, once anchored at the left end and once at
   the right end (forward: words placed as early as the evidence allows after the earlier anchor;
   backward: as late as allowed before the later anchor).  A word is accepted only where both
   placements agree within 80 ms, its per-character support over a blank-only path exceeds `margin`,
   and no other written word of similar length explains its interval better (distractor rank 0).
4. Words that fail stay out of the word timeline; their interval remains an unexplained vocal span.
`margin` is chosen on development excerpts; evaluation is scored once with it.
Timing uses the M3 music-model calibration (onset -65.7 ms, offset +61.2 ms).
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_oracle as O  # noqa: E402
import e5_score  # noqa: E402

ON_CAL, OFF_CAL = -0.0657, 0.0612


def nw(a, b):
    """Monotonic alignment of token lists a, b; returns list of (i, j) matched pairs."""
    n, m = len(a), len(b)
    S = np.zeros((n + 1, m + 1))
    P = np.zeros((n + 1, m + 1), np.int8)
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            c = [S[i - 1, j - 1] + (1 if a[i - 1] == b[j - 1] and a[i - 1] else -0.5), S[i - 1, j], S[i, j - 1]]
            P[i, j] = int(np.argmax(c))
            S[i, j] = c[P[i, j]]
        # gaps cost nothing: the performance may skip or add anything
    i, j, out = n, m, []
    while i > 0 and j > 0:
        if P[i, j] == 0:
            if a[i - 1] == b[j - 1] and a[i - 1]:
                out.append((i - 1, j - 1))
            i, j = i - 1, j - 1
        elif P[i, j] == 1:
            i -= 1
        else:
            j -= 1
    return out[::-1]


def viterbi_path(lp, bg, seqs):
    """Viterbi over a concatenation of words (background allowed around/between).
    Returns per-word (first_frame, last_frame) or None if it cannot fit."""
    seq, owner = [], []
    for w, s in enumerate(seqs):
        seq += s
        owner += [w] * len(s)
    T = len(lp)
    S = 2 * len(seq) + 1
    if T < len(seq):
        return None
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
    bp = np.zeros((T, S), np.int16)
    for t in range(1, T):
        c0 = a
        c1 = np.concatenate(([neg], a[:-1]))
        c2 = np.where(skip, np.concatenate(([neg, neg], a[:-2])), neg)
        st = np.stack([c0, c1, c2])
        k = st.argmax(0)
        bp[t] = k
        a = st[k, np.arange(S)] + E[t]
    s = S - 1 if a[S - 1] >= a[S - 2] else S - 2
    if a[s] < -1e8:
        return None
    states = np.zeros(T, int)
    for t in range(T - 1, -1, -1):
        states[t] = s
        s -= bp[t, s]
    span = {}
    for t, s in enumerate(states):
        if s % 2 == 1:
            w = owner[s // 2]
            f0, f1 = span.get(w, (t, t))
            span[w] = (min(f0, t), max(f1, t))
    return [span.get(w) for w in range(len(seqs))]


def uncovered(lo, hi, words, min_len=0.12):
    cur, out = lo, []
    for w in sorted(words, key=lambda w: w["start"]):
        if w["end"] <= lo or w["start"] >= hi:
            continue
        if w["start"] - cur >= min_len:
            out.append((cur, w["start"]))
        cur = max(cur, w["end"])
    if hi - cur >= min_len:
        out.append((cur, hi))
    return out


def hypotheses(k, timeline, lyrics, stream, lo_s, hi_s):
    lead = sorted([w for w in timeline if w.get("source") != "backing"], key=lambda w: w["start"])
    a = [e4.norm(w["text"]) for w in lead]
    b = [e4.norm(w["text"]) for w in lyrics]
    pairs = nw(a, b)
    pj = {i: j for i, j in pairs}
    anchors = [(i, j) for i, j in pairs if (i - 1 in pj and pj[i - 1] == j - 1) or (i + 1 in pj and pj[i + 1] == j + 1)]
    out = []
    for (i0, j0), (i1, j1) in zip(anchors, anchors[1:]):
        missing = lyrics[j0 + 1:j1]
        if not missing or len(missing) > 12:
            continue
        L, R = lead[i0]["end"], lead[i1]["start"]
        if R - L < 0.12 or not (lo_s <= L < hi_s):
            continue
        present = {e4.norm(w["text"]) for w in lead[i0 + 1:i1]}
        miss = [m for m in missing if e4.norm(m["text"]) not in present]
        for u0, u1 in uncovered(L, R, lead):
            out.append({"interval": (u0, u1), "words": [m["text"] for m in miss], "anchors": (lead[i0]["text"], lead[i1]["text"])})
    return out, len(anchors)


def place(stream, iv, words, distractors, margin):
    u0, u1 = iv
    a = max(0, int((u0 - stream.t0) / stream.hop))
    b = min(len(stream.lp), int((u1 - stream.t0) / stream.hop) + 1)
    lp, bg = stream.lp[a:b], stream.bg[a:b]
    seqs = [stream.seq(w) for w in words]
    keep = [i for i, s in enumerate(seqs) if s]
    if not keep or b - a < 3:
        return []
    acc = []
    # try every contiguous sub-sequence of the missing words, longest first (performances skip words)
    tried = set()
    for n in range(len(keep), 0, -1):
        for s0 in range(0, len(keep) - n + 1):
            idx = keep[s0:s0 + n]
            sq = [seqs[i] for i in idx]
            if sum(map(len, sq)) > (b - a):
                continue
            fw = viterbi_path(lp, bg, sq)
            if fw is None:
                continue
            # backward: same search on time-reversed frames and reversed spellings
            bw = viterbi_path(lp[::-1], bg[::-1], [s[::-1] for s in sq[::-1]])
            if bw is None:
                continue
            bw = [(len(lp) - 1 - q[1], len(lp) - 1 - q[0]) if q else None for q in bw[::-1]]
            for wi, f, g in zip(idx, fw, bw):
                if f is None or g is None or wi in tried:
                    continue
                if abs(f[0] - g[0]) * stream.hop > 0.08:
                    continue
                f0, f1 = f[0], f[1] + 1
                seg_lp, seg_bg = lp[max(0, f0 - 2):f1 + 2], bg[max(0, f0 - 2):f1 + 2]
                null = float(seg_bg.sum())
                sup = (O.forced(seg_lp, seqs[wi], seg_bg) - null) / len(seqs[wi])
                if sup < margin:
                    continue
                rank = 0
                for d in distractors:
                    ds = stream.seq(d)
                    if ds and e4.norm(d) != e4.norm(words[wi]) and abs(len(ds) - len(seqs[wi])) <= 1:
                        if (O.forced(seg_lp, ds, seg_bg) - null) / len(ds) >= sup:
                            rank += 1
                if rank:
                    continue
                tried.add(wi)
                acc.append({"text": words[wi], "start": stream.t0 + (a + f0) * stream.hop + ON_CAL,
                            "end": stream.t0 + (a + f1) * stream.hop + OFF_CAL, "source": "lead",
                            "timing": "lyric-reconstruction", "support": float(sup)})
    return acc


def span_hypotheses(events_json, timeline, lo_s, hi_s):
    """Unexplained vocal spans from the lyric-independent E6 event layer that the timeline does not cover."""
    d = json.loads(Path(events_json).read_text())
    lead = [w for w in timeline if w.get("source") != "backing"]
    out = []
    for r in d["regions"]:
        for u in r["unexplained_spans"]:
            if u["end"] - u["start"] < 0.25 or not (lo_s <= u["start"] < hi_s):
                continue
            for iv in uncovered(u["start"] - 0.05, u["end"] + 0.05, lead, 0.25):
                out.append(iv)
    return out


def line_repeat(stream, iv, lyrics, margin, delta):
    """Any written n-gram (1-4 words) as a hypothesis for an unexplained span: performed repeats of
    lines or words the monotonic alignment cannot place.  Accept the best only if it clears `margin`
    per character over the blank-only path and beats the best different text by `delta`."""
    u0, u1 = iv
    a = max(0, int((u0 - stream.t0) / stream.hop))
    b = min(len(stream.lp), int((u1 - stream.t0) / stream.hop) + 1)
    lp, bg = stream.lp[a:b], stream.bg[a:b]
    if b - a < 4:
        return []
    null = float(bg.sum())
    toks = [l for l in lyrics]
    cands = {}
    for n in (1, 2, 3, 4):
        for i in range(len(toks) - n + 1):
            words = toks[i:i + n]
            key = " ".join(e4.norm(w) for w in words)
            if key in cands:
                continue
            seqs = [stream.seq(w) for w in words]
            if not all(seqs):
                continue
            flat = sum(seqs, [])
            if len(flat) > (b - a) or len(flat) < 2:
                continue
            sc = (O.forced(lp, flat, bg) - null) / len(flat)
            # reward explaining more of the span: penalise frames left to blank inside voiced material
            cands[key] = (sc, words, seqs)
    if not cands:
        return []
    ranked = sorted(cands.values(), key=lambda c: -c[0])
    best = ranked[0]
    second = ranked[1][0] if len(ranked) > 1 else -9
    if best[0] < margin or best[0] - second < delta:
        return []
    path = viterbi_path(lp, bg, best[2])
    if path is None:
        return []
    out = []
    for w, q in zip(best[1], path):
        if q is None:
            continue
        out.append({"text": w, "start": stream.t0 + (a + q[0]) * stream.hop + ON_CAL,
                    "end": stream.t0 + (a + q[1] + 1) * stream.hop + OFF_CAL, "source": "lead",
                    "timing": "lyric-span-repeat", "support": float(best[0]), "margin_over_next": float(best[0] - second)})
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--events", type=Path, required=True)
    for x in ("corpus", "grapheme", "align", "timeline", "out"):
        ap.add_argument(f"--{x}", type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    W = json.loads(args.timeline.read_text())
    data = {}
    t0 = time.time()
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        z = np.load(args.grapheme / f"{k}-master-music-int8.npz", allow_pickle=False)
        m = json.loads(str(z["meta"]))
        st = O.Stream("music/master", z["logprobs"], m["frame0_master_s"] + 0.01, m["frame_hop_s"], m["labels"], m["blank"], m["separator"], "music")
        lyrics = json.loads((args.align / k / "words.json").read_text())
        hyp, n_anchor = hypotheses(k, W[k], lyrics, st, ann["start"], ann["start"] + ann["duration"])
        spans = span_hypotheses(args.events / f"{k}-timeline.json", W[k], ann["start"], ann["start"] + ann["duration"])
        data[k] = (ann, st, hyp, n_anchor, [l["text"] for l in lyrics], spans)
    prep = time.time() - t0
    cache = {}

    MODE = {"span": None}

    def build(k, margin):
        ann, st, hyp, _, lyr, spans = data[k]
        key = (k, margin)
        if key not in cache:
            add = []
            for h in hyp:
                add += place(st, h["interval"], h["words"], lyr, margin)
            cache[key] = add
        extra = []
        if MODE["span"] is not None:
            m2, d2 = MODE["span"]
            key2 = (k, "span", m2, d2)
            if key2 not in cache:
                acc = []
                for iv in spans:
                    acc += line_repeat(st, iv, lyr, m2, d2)
                cache[key2] = acc
            extra = [w for w in cache[key2] if not any(w["start"] < x["end"] and w["end"] > x["start"] for x in cache[key])]
        return sorted(W[k] + cache[key] + extra, key=lambda w: w["start"])

    keys = ("word_fix_20", "word_fix_50", "word_fix_100", "word_fix_200", "word_fix_500", "occurrence_fix", "duplicate", "insertion")

    def tot(ids, margin):
        t = dict.fromkeys(keys, 0)
        for k in ids:
            s = e5_score.score(build(k, margin) if margin is not None else W[k], e4.reference(data[k][0]))
            for x in keys:
                t[x] += s.get(x, 0)
        return t

    grid = (0.5, 1.0, 1.5, 2.0, 3.0, 4.0)
    base_dev = tot(e4.DEV, None)
    fit = {m: tot(e4.DEV, m) for m in grid}
    best = min(grid, key=lambda m: (fit[m]["word_fix_100"], fit[m]["occurrence_fix"], -m))
    rep = {"margin": best, "fit_on": list(e4.DEV), "prep_s": round(prep, 1),
           "hypothesis_intervals": {k: len(data[k][2]) for k in data}, "anchors": {k: data[k][3] for k in data},
           "development": {"E6": base_dev, "E7b": fit[best], "grid": fit},
           "evaluation": {"E6": tot(e4.HELD, None), "E7b": tot(e4.HELD, best)}}
    # stage 2: repeated written lines in unexplained spans, chosen on development with stage 1 fixed
    span_grid = [(m2, d2) for m2 in (1.0, 2.0, 3.0, 4.0) for d2 in (0.25, 0.5, 1.0)]
    sfit = {}
    for g in span_grid:
        MODE["span"] = g
        sfit[g] = tot(e4.DEV, best)
    gbest = min(span_grid, key=lambda g: (sfit[g]["word_fix_100"], sfit[g]["occurrence_fix"], -g[0], -g[1]))
    MODE["span"] = gbest
    rep["span_stage"] = {"margin": gbest[0], "delta": gbest[1], "n_spans": {k: len(data[k][5]) for k in data},
                         "development": sfit[gbest], "evaluation": tot(e4.HELD, best),
                         "grid": {f"{g[0]}/{g[1]}": sfit[g] for g in span_grid}}
    ins = {}
    for k in data:
        words = [w for w in build(k, best) if w.get("timing") in ("lyric-reconstruction", "lyric-span-repeat")]
        ref = e4.reference(data[k][0])
        good = sum(any(e4.norm(r["text"]) == e4.norm(w["text"]) and abs(r["start"] - w["start"]) <= 0.2 for r in ref) for w in words)
        ins[k] = {"inserted": len(words), "match_ref_within_200ms": int(good), "words": words}
    rep["insertions"] = {k: {x: v for x, v in d.items() if x != "words"} for k, d in ins.items()}
    (args.out / "reconstruct-report.json").write_text(json.dumps(rep, indent=1, default=float))
    (args.out / "reconstruct-insertions.json").write_text(json.dumps(ins, indent=1, default=float))
    (args.out / "E7b_timeline.json").write_text(json.dumps({k: build(k, best) for k in data}, indent=1, default=float))
    print(json.dumps({x: rep[x] for x in ("margin", "hypothesis_intervals", "anchors", "insertions")}, default=float))
    for sp in ("development", "evaluation"):
        print(sp, "E6", rep[sp]["E6"])
        print(sp, "E7b", rep[sp]["E7b"])
        print(sp, "E7b+span", rep["span_stage"][sp], rep["span_stage"]["margin"], rep["span_stage"]["delta"])


if __name__ == "__main__":
    main()
