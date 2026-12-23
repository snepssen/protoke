"""E3 paired comparison using cached native words. No write-back or trained weights in studio."""

import json, re
import numpy as np
from scipy import signal
from scipy.signal import find_peaks
import e4_reconcile as e4
import e5_score as e5
import e7_repeats as e7
from songs import native, track, infer, repeated
from samples import read
from continuity import ROOT, Model, direct, context
from edges import distribution, dump, adaptive
from local import proposal


def compare_words(bundle):
    ref = hyp = fix = 0
    before = []
    after = []
    broken = [0, 0]
    moves = [0, 0]
    for base, new, truth in bundle:
        a = e5.score(base, truth)
        b = e5.score(new, truth)
        ref += len(truth)
        hyp += len(new)
        fix += b["word_fix_100"]
        for original, proposed in zip(base, new):
            for i, k in enumerate(("start", "end")):
                moves[i] += int(original[k] != proposed[k])
        for i, j in a["pairs"]:
            if a["classes"][j] not in ("exact", "normalised"):
                continue
            for n, k in enumerate(("start", "end")):
                orig = abs(base[i][k] - truth[j][k])
                changed = abs(new[i][k] - truth[j][k])
                broken[n] += int(orig <= 0.1 < changed)
        for i, j in b["pairs"]:
            if b["classes"][j] in ("exact", "normalised"):
                after.append([(new[i][k] - truth[j][k]) * 1000 for k in ("start", "end")])
        before.append(b["word_fix_200"])
    return dict(
        on=distribution([q[0] for q in after], ref, hyp),
        off=distribution([q[1] for q in after], ref, hyp),
        moves=moves,
        broken100=broken,
        fix100=fix,
        fix200=sum(before),
    )


def repeat_search(y, t, x, p, z, sr, words, hidden=None):
    clock = t / sr
    env = context(x)[:, 10:40]
    env = e7.unit(env - env.mean(1, keepdims=True))
    candidates = find_peaks(adaptive(x, p, z)[:, 0], height=0.55, distance=14)[0]
    if hidden:
        with np.load(hidden) as h:
            meta = json.loads(str(h["meta"]))
            H = e7.unit(h["hidden"].astype("f"))
        ht = meta["frame0_master_s"] + 0.01 + np.arange(len(H)) * meta["frame_hop_s"]
    runs = []

    def label(a):
        return next(
            (re.sub(r"[^a-z]", "", w["text"].lower()) for w in words if abs(w["start"] - a) < 0.08),
            "",
        )

    def frag(data, ts, a, b):
        return data[np.searchsorted(ts, np.linspace(a, b, 8, endpoint=False)).clip(max=len(ts) - 1)]

    for i, j, l in zip(candidates, candidates[1:], candidates[2:]):
        a, b, c = clock[[i, j, l]]
        if not 0.038 < b - a < 0.55 or not 0.55 < (c - b) / (b - a) < 1.8:
            continue
        spec = float((frag(env, clock, a, b) * frag(env, clock, b, c)).sum(1).mean())
        emb = float((frag(H, ht, a, b) * frag(H, ht, b, c)).sum(1).mean()) if hidden else 0
        left, right = (t[[i, j]] - t[0]).astype(int)
        n = min(right - left, int(0.1 * sr), len(y) - right - 50)
        if n < 64:
            continue
        u = y[left : left + n]
        v = y[right : right + n]
        wave = float(
            signal.correlate(u, v, mode="same", method="fft").max()
            / (np.linalg.norm(u) * np.linalg.norm(v) + 1e-8)
        )
        lexical = bool(label(a) and label(a) == label(b))
        score = 0.35 * spec + 0.32 * emb + 0.18 * wave + 0.15 * p[j, 3] + 0.25 * lexical
        if score < 0.52 or z[j, 5] > 0.7 or x[j, 30] < x[i, 30] - 14:
            continue
        if runs and abs(runs[-1]["end"] - b) < 0.001:
            runs[-1]["fragments"].append([b, c])
            runs[-1].update(end=c, count=runs[-1]["count"] + 1)
        else:
            runs.append(
                dict(
                    start=a,
                    end=c,
                    count=2,
                    fragments=[[a, b], [b, c]],
                    support=[spec, emb, wave, lexical],
                )
            )
    return runs


def main():
    m = Model()
    groups = {}
    reps = {}
    proposals = {}
    for k, W in native().items():
        ann = track(k)
        start = ann["start"]
        duration = ann["duration"]
        f = ann["sources"]["lead"]["path"]
        t, x, p, sr = infer(f, start, duration, direct)
        z = m(x, p)
        y, _ = read(f, round(sr * start), round(sr * duration))
        hidden = ROOT / f"runs/e5b/grapheme/{k}-lead-music-fp32-hidden.npz"
        candidates = dict(
            E9=repeated(t, p, sr, direct.h),
            embedding=repeated(t, p, sr, direct.h, hidden),
            combined=repeat_search(y, t, x, p, z, sr, W, hidden),
        )
        reps[k] = {key: e7.score(v, *e7.real_reference(ann)) for key, v in candidates.items()}
        truth = e4.reference(ann)
        groups[k] = {}
        for mode in ("native", "snap", "gated"):
            changed = [proposal(w, t, p, sr, mode == "gated") for w in W] if mode != "native" else W
            groups[k][mode] = (W, changed, truth)
        proposals[k] = dict(
            edits=[[a, b] for a, b in zip(W, groups[k]["gated"][1]) if a != b],
            runs=candidates["combined"],
        )
        print(k, len(W), flush=True)
    stats = {}
    for label, keys in [
        ("dev", list(groups)[:5]),
        ("evaluation", list(groups)[5:]),
        ("all", list(groups)),
    ] + [(k, [k]) for k in groups]:
        stats[label] = {
            mode: compare_words([groups[k][mode] for k in keys])
            for mode in ("native", "snap", "gated")
        }
        stats[label]["repeat"] = {
            kind: e7.summarise([reps[k][kind] for k in keys])
            for kind in ("E9", "embedding", "combined")
        }
    dump("words", stats)
    dump("proposals", proposals)


if __name__ == "__main__":
    main()
