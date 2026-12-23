"""Consonant search with an explicit null and independently anchored suffix."""

from collections import defaultdict, Counter
import sys
import numpy as np
from scipy import signal
from sklearn.ensemble import ExtraTreesClassifier
from continuity import inputs, measure, direct
from recovery import refs
from samples import VOWELS, FRIC, PAUSE, read
from joint import save, V, load
from evidence import U


def kind(phone):
    if phone in VOWELS:
        return "vowel"
    if phone in PAUSE:
        return "quiet"
    if phone in FRIC:
        return "noise"
    if phone in {"n", "m", "ng"}:
        return "nasal"
    if phone in {"l", "w", "r", "y"}:
        return "glide"
    return "stop"


def train():
    xs = []
    ys = []
    for c in inputs("train"):
        if c.group != "sing":
            continue
        t, x, _ = measure(c.x, c.sr)
        for a, b, phone in c.events:
            s = np.flatnonzero((t >= a) & (t < b))[::5]
            xs.extend(x[s])
            ys.extend([phone] * len(s))
    return ExtraTreesClassifier(
        n_estimators=60, min_samples_leaf=5, max_features=0.32, random_state=13, n_jobs=1
    ).fit(xs, ys)


def softmask(n, a, b, fade):
    # No instantaneous jump at the edge. Keep suffix sample coordinates unchanged.
    ramp = np.arange(n)
    return np.minimum(
        np.clip((ramp - a + fade) / fade, 0, 1), np.clip((b + fade - ramp) / fade, 0, 1)
    )


def conditions(c, seq, bed):
    sr = c.sr
    start, b = seq[0][:2]
    a, b = round(start * sr), round(b * sr)
    y = c.x
    mask = softmask(len(y), a, b, round(0.008 * sr))
    yield "normal", y, start, start
    yield "lateStart", y, b / sr, start
    yield "earlyStart", y, max(0, start - 0.080), start
    yield "deleted", y * (1 - mask), b / sr, None
    atten = np.clip((np.arange(len(y)) - a) / max(1, b - a), 0, 1)
    yield "weak", y * (1 - mask * (0.97 - 0.31 * atten)), b / sr, start
    mid = round((a + b) * 0.5)
    yield "reduced", y * (1 - softmask(len(y), a, mid, round(0.005 * sr))), b / sr, mid / sr
    v = bed[: len(y)]
    ratio = np.std(y[a:b]) / (np.std(v[a:b]) + 1e-6)
    yield "interference", y + v * ratio * 1.35, b / sr, start
    yield "deletedMixed", y * (1 - mask) + v * ratio * 1.35, b / sr, None


def find(t, x, p, prob, names, phones, prior, end, mode):
    def support(phone):
        cls = kind(phone)
        return prob[
            :,
            [i for i, f in enumerate(names) if (kind(f) == cls if mode == "class" else f == phone)],
        ].sum(1)

    first, second = support(phones[0]), support(phones[1])
    ids = np.flatnonzero((t >= prior - 0.32) & (t <= min(prior + 0.25, end - 0.012)))
    if not len(ids):
        return dict(score=0.0, span=None, suffix=None)
    # Backward search uses the start of the surviving region. No forced initial.
    hop = t[1] - t[0]

    def local(q, j, h):
        return q[max(0, j) : min(len(q), j + h)].mean() if j < len(q) else 0.0

    h = max(1, round(0.028 / hop))

    def suffix(i):
        return (
            0.47 * p[i, 0] + 0.18 * p[i, 1] + 0.6 * local(second, i, h) - 0.85 * abs(t[i] - prior)
        )

    choices = ids[t[ids] >= prior - 0.085]
    if not len(choices):
        return dict(score=0.0, span=None, suffix=None)
    j = max(choices, key=suffix)
    # Forward attack evidence plus backwards consistency with the suffix.
    options = []
    for i in ids[(t[ids] <= t[j] - 0.017) & (t[ids] >= t[j] - 0.295)]:
        if p[i, 0] < 0.16 or p[i, 0] < max(p[max(0, i - 2) : i + 3, 0]):
            continue
        support0 = first[i:j].mean()
        confidence = (
            0.34 * p[i, 0]
            + 0.52 * support0
            + 0.16 * p[j, 0]
            - 0.27 * p[i:j, 2].mean()
            - 0.35 * abs(t[i] - prior)
        )
        options.append((confidence, i))
    if not options:
        return dict(score=0.0, span=None, suffix=t[j])
    score, i = max(options)
    return dict(score=score, span=[t[i], t[j]], suffix=t[j])


def trials(split, clf):
    backing, rate = read(U / "overlap.backing.wav")
    records = []
    accuracy = Counter()
    for c in inputs(split):
        if c.group != "sing":
            continue
        examples = list(refs(c))
        if not examples:
            continue
        bed = signal.resample_poly(backing, c.sr, rate)
        for word, seq in examples:
            if len(seq) < 2:
                continue
            phones = [q[2] for q in seq]
            for label, y, prior, start in conditions(c, seq, bed):
                # Slice for computation only. All hypotheses see a padded acoustic neighbourhood.
                a = max(0, round((prior - 0.56) * c.sr))
                b = min(len(y), round((prior + 0.55) * c.sr))
                t, x, _ = measure(y[a:b].astype("f"), c.sr)
                ts = (t + a) / c.sr
                p = direct(x)
                probs = clf.predict_proba(x)
                if label == "normal":
                    for left, right, phone in seq:
                        ids = (ts >= left) & (ts < right)
                        if not ids.any() or right > ts[-1]:
                            continue
                        means = probs[ids].mean(0)
                        classes = defaultdict(float)
                        for name, v in zip(clf.classes_, means):
                            classes[kind(name)] += v
                        accuracy.update(
                            dict(
                                total=1,
                                phone=int(clf.classes_[means.argmax()] == phone),
                                broad=int(max(classes, key=classes.get) == kind(phone)),
                            )
                        )
                for mode in ("class", "phone"):
                    pred = find(ts, x, p, probs, clf.classes_, phones, prior, seq[-1][1], mode)
                    records.append(
                        dict(
                            clip=c.name,
                            word=word,
                            rate=c.sr,
                            trial=label,
                            prior=prior,
                            expected=start,
                            trueSuffix=seq[1][0],
                            mode=mode,
                            **pred,
                        )
                    )
    return records, accuracy


def score(rows, cut):
    totals = defaultdict(Counter)
    for r in rows:
        a = r["span"]
        claim = bool(a and r["score"] >= cut)
        present = r["expected"] is not None
        success = (
            claim
            and present
            and abs(a[0] - r["expected"]) <= 0.03
            and abs(a[1] - r["trueSuffix"]) <= 0.03
        )
        suffix = r["suffix"] is not None and abs(r["suffix"] - r["trueSuffix"]) <= 0.03
        totals[r["trial"]].update(
            dict(
                n=1,
                claim=int(claim),
                both30=int(success),
                suffix30=int(suffix),
                withoutInitial30=int(suffix and not claim),
            )
        )
    return totals


def choose(rows):
    trace = []
    for threshold in np.arange(0.15, 0.81, 0.025).round(3):
        q = score(rows, threshold)
        utility = sum(
            v["both30"] - 0.2 * (v["claim"] - v["both30"])
            for k, v in q.items()
            if not k.startswith("deleted")
        ) - 2 * sum(q[k]["claim"] for k in ("deleted", "deletedMixed"))
        trace.append((utility, threshold))
    return max(trace)[1]


def main(stage):
    if stage != "dev":
        from freeze import check

        check()
    clf = train()
    for split in ["dev"] if stage == "dev" else ["test", "hold"]:
        records, acc = trials(split, clf)
        print(split, acc)
        grid = {}
        for mode in ("class", "phone"):
            table = [r for r in records if r["mode"] == mode]
            cut = choose(table) if stage == "dev" else load("frozen.json")["initial"][mode]
            grid[mode] = cut
            for r in table:
                r["state"] = "unresolved"
                if r["span"] and r["score"] >= cut:
                    diff = r["span"][0] - r["prior"]
                    r["state"] = (
                        "earlier" if diff < -0.03 else "later" if diff > 0.03 else "at prior"
                    )
                elif r["suffix"] is not None:
                    r["state"] = "skip, absence unverified"
            print(mode, cut, score(table, cut), flush=True)
        if stage == "dev":
            save("initial-cuts", grid)
        save(
            "initial-" + split,
            dict(
                classification=acc,
                cuts=grid,
                metrics={
                    mode: score([r for r in records if r["mode"] == mode], cut)
                    for mode, cut in grid.items()
                },
                cases=records,
            ),
        )


if __name__ == "__main__":
    main(sys.argv[1])
