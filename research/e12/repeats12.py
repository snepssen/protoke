"""Hierarchical neighbouring recurrence. Unnamed fragments never become lyric words."""

import numpy as np
from scipy import signal
from evidence import DEV, EVAL, dump, features, native, track, read
import e7_repeats as e7
from e5_score import norm


def classify(sim, wave, level, continuity, bleed):
    if wave > 0.88 and level < -5:
        return "possible echo"
    if bleed > 6:
        return "competing source"
    if continuity > 0.65:
        return "continuation"
    if sim > 0.69 or (wave > 0.55 and sim > 0.48):
        return "possible repeat"
    return "unknown"


def correlate(u, v):
    n = min(len(u), len(v))
    if n < 24:
        return 0.0
    return float(
        signal.correlate(u[:n], v[:n], mode="same", method="fft").max()
        / (np.linalg.norm(u[:n]) * np.linalg.norm(v[:n]) + 1e-10)
    )


def analyse(f, y, words):
    t = f["t"]
    sr = int(f["sr"])
    ts = t / sr
    env = f["env"]

    def descriptor(a, b):
        ix = np.searchsorted(ts, np.linspace(a, b, 14, endpoint=False)).clip(0, len(ts) - 1)
        return env[ix], np.median(f["lead"][ix]), np.median(f["back"][ix] - f["lead"][ix])

    def pair(a, b, c, d):
        u, l, _ = descriptor(a, b)
        v, m, bleed = descriptor(c, d)
        sim = float(
            np.mean((u * v).sum(1) / (np.linalg.norm(u, axis=1) * np.linalg.norm(v, axis=1) + 1e-6))
        )
        ix = np.searchsorted(ts, c).clip(0, len(t) - 1)
        continuity = float(f["z"][ix, 5])

        def audio(s, e):
            i = max(0, round(s * sr) - int(t[0]))
            return y[i : i + round(sr * min(e - s, 0.15))]

        wave = correlate(audio(a, b), audio(c, d))
        label = classify(sim, wave, m - l, continuity, bleed)
        return dict(
            label=label,
            similarity=sim,
            wave=wave,
            levelChange=m - l,
            continuity=continuity,
            bleed=bleed,
        )

    runs = []
    peaks = signal.find_peaks(f["a"][:, 0], height=0.57, distance=14)[0]
    for i, j, h in zip(peaks, peaks[1:], peaks[2:]):
        a, b, c = ts[[i, j, h]]
        if not (0.038 < b - a < 0.48 and 0.65 < (c - b) / (b - a) < 1.55):
            continue
        support = pair(a, b, b, c)
        if support["label"] != "possible repeat":
            continue
        if runs and runs[-1]["end"] == b:
            runs[-1]["fragments"].append([b, c])
            runs[-1]["end"] = c
            runs[-1]["count"] += 1
        else:
            runs.append(
                dict(
                    start=a,
                    end=c,
                    count=2,
                    fragments=[[a, b], [b, c]],
                    support=support,
                    kind="unknown repeated fragment",
                )
            )
    # Require either a third attack or a strongly matched pair, never attach text to this tier.
    short = [r for r in runs if r["count"] >= 3 or r["support"]["similarity"] > 0.86]
    names = [norm(w["text"]) for w in words]
    seq = []
    for n in range(min(32, len(words) // 2), 0, -1):
        for i in range(len(words) - 2 * n + 1):
            if not names[i] or names[i : i + n] != names[i + n : i + 2 * n]:
                continue
            u, v = words[i], words[i + n]
            lo, hi = u["start"], words[i + 2 * n - 1]["end"]
            if any(z["start"] <= lo and z["end"] >= hi for z in seq):
                continue
            a, b, c, d = lo, words[i + n - 1]["end"], v["start"], hi
            if c - b > 2.5 or b <= a or d <= c:
                continue
            evidence = pair(a, b, c, d)
            if (
                evidence["label"] in ("possible echo", "competing source")
                or evidence["similarity"] < 0.18
            ):
                continue
            seq.append(
                dict(
                    start=a,
                    end=d,
                    count=2,
                    fragments=[[a, b], [c, d]],
                    kind="word" if n == 1 else "phrase",
                    wordsPerUnit=n,
                    support=evidence,
                )
            )
    return dict(
        raw=runs,
        fragments=short,
        words=seq,
        hierarchy=seq
        + [
            r
            for r in short
            if not any(w["start"] < r["end"] and w["end"] > r["start"] for w in seq)
        ],
    )


def main():
    allruns = {}
    scores = {}
    for k, W in native().items():
        f = features(k)
        ann = track(k)
        y, _ = read(
            ann["sources"]["lead"]["path"],
            int(ann["start"] * f["sr"]),
            int(ann["duration"] * f["sr"]),
        )
        alt = analyse(f, y, W)
        allruns[k] = alt["hierarchy"]
        scores[k] = {m: e7.score(v, *e7.real_reference(ann)) for m, v in alt.items()}
    out = {
        label: {m: e7.summarise([scores[k][m] for k in keys]) for m in scores["01"]}
        for label, keys in [("dev", DEV), ("evaluation", EVAL), ("all", DEV + EVAL)]
    }
    dump("repeats", out)
    dump("runs", allruns)
    for k, r in out["all"].items():
        print(k, r["runs_found"], r["detections"], r["off_reference"], r["on_sustained"])


if __name__ == "__main__":
    main()
