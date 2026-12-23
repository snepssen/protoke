"""Cross-fitted boundary ownership. Truth is attached only after all inputs are built."""

import sys, hashlib
from pathlib import Path
from collections import defaultdict, Counter
import numpy as np
from sklearn.ensemble import ExtraTreesRegressor
from scipy.signal import find_peaks
from evidence import T, DEV, EVAL, dump, load, features, native, track
from songs11 import compare_words
import e4_reconcile as e4
import e5_score as e5
import e6_features
from edges import distribution

KEYS = ["start", "end"]


def locked(w):
    return (
        w.get("manual")
        or not w.get("timing_reliable", True)
        or w.get("timingStatus", w.get("status"))
        in ("manuallyVerified", "manuallyLocked", "deliberatelyUntimed")
    )


def observe(k, words):
    f = features(k)
    t, x, p, z, a, sr, env, lead, back = [
        f[h] for h in ("t", "x", "p", "z", "a", "sr", "env", "lead", "back")
    ]
    ts = t / sr

    def ix(time):
        return int(np.clip(np.searchsorted(ts, time), 0, len(t) - 1))

    def lane(i):
        return np.median((lead - back)[max(0, i - 15) : i + 16])

    def peak(i, j):
        return a[max(0, i - 14) : i + 15, j].max()

    # Immutable seeds. No reference labels or corrected candidates enter the bank.
    bank = defaultdict(list)
    for i, w in enumerate(words):
        b, e = ix(w["start"]), ix(w["end"])
        if (
            w["timing"] == "music-onset"
            and min(peak(b, 0), peak(e, 1)) > 0.62
            and e - b > 35
            and lane((b + e) // 2) > -5
        ):
            bank[e5.norm(w["text"])].append((i, b, e))

    def fingerprint(b, e):
        return env[np.rint(np.linspace(b, e, 12)).astype(int).clip(0, len(t) - 1)]

    def similarity(q, r):
        return np.mean(
            np.sum(q * r, axis=1) / (np.linalg.norm(q, axis=1) * np.linalg.norm(r, axis=1) + 1e-6)
        )

    result = []
    for i, w in enumerate(words):
        start, end = w["start"], w["end"]
        prev = words[i - 1]["end"] if i else start - 1
        nxt = words[i + 1]["start"] if i + 1 < len(words) else end + 1
        b, e = ix(start), ix(end)
        key = e5.norm(w["text"])
        peers = [fingerprint(u, v) for l, u, v in bank[key] if l != i]
        my = fingerprint(b, e)
        peer = max(peers, key=lambda r: similarity(my, r)) if peers else None
        sim = similarity(my, peer) if peers else -1
        phones = e6_features.classes(key) if key.isascii() and key.isalpha() else (None, None)
        for side, prior in enumerate((start, end)):
            j = ix(prior)
            neighbor = (prev, nxt)[side]
            opposite = (end, start)[side]
            angle = 1 if side else -1
            q = ix(neighbor)
            usable = ts[0] + 0.01 <= prior <= ts[-1] - 0.01 and not locked(w)
            radius = 132 if side else 66
            lo, hi = max(0, j - radius), min(len(ts), j + radius + 1)
            ids = find_peaks(a[lo:hi, side], height=0.32, distance=10)[0] + lo
            ids = [
                h
                for h in ids
                if (ts[h] - opposite) * angle > 0.045 and (ts[h] - neighbor) * angle < 0.1
            ]

            # Neighbour can support contact, but does not veto an existing overlap.
            def support(h):
                return (
                    a[h, side]
                    + 0.18 * a[h, 1 - side]
                    - 0.28 * z[h, 5]
                    + 0.15 * max(-1, min(1, lane(h) / 15))
                )

            cand = sorted(ids, key=lambda h: support(h) - 2.4 * abs(prior - ts[h]), reverse=True)
            best = cand[0] if cand else j
            physical = {
                "closure": float(p[j, 2]),
                "frication": float(p[j, 4]),
                "continuity": float(z[j, 5]),
                "spectralChange": float(x[j, 35]),
                "edge": float(peak(j, side)),
                "sourceDB": float(lane(j)),
            }
            # Energy end and late tails are proxies only. No F0 cutoff.
            quiet = np.flatnonzero(
                lead[j : j + 160] < max(-68, np.median(lead[max(0, j - 30) : j + 1]) - 20)
            )
            energy = float(ts[j + quiet[0]]) if len(quiet) else None
            hints = defaultdict(list)

            def add(name, *args):
                hints[name].extend(args)

            add(
                "identity",
                len(key),
                w["timing"] == "music-onset",
                w["timing"] == "music-gap",
                end - start,
            )
            add(
                "phone",
                *[
                    phones[side] == c
                    for c in ("fricative", "plosive", "nasal", "vowel", "glide", "affricate")
                ],
            )
            add(
                "neighbor",
                neighbor - prior,
                nxt - end,
                start - prev,
                peak(q, 1 - side),
                peak(ix(opposite), 1 - side),
                ts[best] - neighbor,
            )
            add("template", sim, len(peers))
            add(
                "anchor",
                peak(j, side),
                peak(j, 1 - side),
                ts[best] - prior,
                len(ids),
                peak(best, side),
                p[j, side],
                z[j, side],
            )
            add("source", lane(j), lane((b + e) // 2))
            add("contour", z[j, 5], x[j, -1], x[j, 35])
            for n in (-100, -60, -32, -14, 0, 14, 32, 60, 100):
                r = max(0, min(len(ts) - 1, j + n))
                add(
                    "contour",
                    z[r, 5],
                    x[r, -4],
                    x[r, 30],
                    x[r, 37] - x[r, 36],
                    p[r, 4],
                    p[r, 2],
                    a[r, side],
                )
            idx = (np.linspace(b, e, 14).astype(int)).clip(0, len(t) - 1)
            add(
                "inside",
                np.mean(z[idx, 5]),
                np.mean(x[idx, -4]),
                np.mean(p[idx, 2]),
                np.max(a[idx, side]),
            )
            alternative = float(prior)
            if peers and sim > 0.48 and cand:

                def match(h):
                    test = fingerprint(b, h) if side else fingerprint(h, e)
                    return similarity(test, peer) + 0.1 * support(h) - 0.6 * abs(ts[h] - prior)

                c = max(cand, key=match)
                if match(c) > sim + 0.06:
                    alternative = float(ts[c])
            result.append(
                dict(
                    song=k,
                    index=i,
                    side=side,
                    prior=prior,
                    word=w["text"],
                    opposite=opposite,
                    neighbor=neighbor,
                    candidates=[[ts[h], support(h)] for h in cand[:10]],
                    hints=dict(hints),
                    physical=physical,
                    phone=phones[side],
                    energyFall=energy if side else None,
                    template=alternative,
                    usable=usable,
                    rate=int(sr),
                )
            )
    return result


def attach(rows, W):
    truth = e4.reference(track(rows[0]["song"]))
    a = e5.score(W, truth)
    pairs = {i: truth[j] for i, j in a["pairs"] if a["classes"][j] in ("exact", "normalised")}
    targets = []
    for r in rows:
        gt = pairs.get(r["index"])
        targets.append(None if gt is None else gt[KEYS[r["side"]]])
    return targets, truth


def predict(tr, ts, side, exclude=()):
    data = [
        (r, y)
        for rows, targets in tr
        for r, y in zip(rows, targets)
        if r["side"] == side and r["usable"]
    ]

    def matrix(rows):
        return np.asarray(
            [[n for k, v in r["hints"].items() if k not in exclude for n in v] for r in rows]
        )

    rows, y = zip(*data)
    d = np.array([v - r["prior"] if v is not None else np.nan for r, v in data])
    valid = np.isfinite(d)
    m = matrix(rows)

    def fit(X, Y):
        return ExtraTreesRegressor(
            n_estimators=96, min_samples_leaf=6, random_state=912, n_jobs=1, max_features=0.65
        ).fit(X, Y)

    trust = fit(m, np.column_stack([valid, abs(d) <= 0.1, abs(d) <= 0.03]))
    shift = fit(m[valid], np.clip(d[valid], -0.32, 0.32))
    v = matrix(ts[side::2])
    return np.column_stack([trust.predict(v), shift.predict(v)])


def score_rows(train, rows, exclude=()):
    return np.stack([predict(train, rows, j, exclude) for j in (0, 1)], axis=1).reshape(-1, 4)


def choose(r, pred, limit, mode="adaptive"):
    ident, good, tight, shift = pred
    old = r["prior"]
    if not r["usable"] or ident < 0.67:
        return old, "unresolved"
    if mode != "unprotected" and (good >= limit or tight > 0.56):
        return old, "protected"
    target = old + shift
    cand = r["candidates"]

    def rank(pair):
        pos, score = pair
        return score * 0.037 - abs(target - pos)

    if mode == "nearest":
        return (
            (cand[0][0], "local") if cand and abs(cand[0][0] - old) < 0.09 else (old, "unresolved")
        )
    if mode == "template" and r["template"] != old:
        target = 0.55 * target + 0.45 * r["template"]
    if mode == "regression":
        return target, "inferred"
    if abs(shift) < 0.012:
        return old, "unresolved"
    if (
        mode != "noNeighbor"
        and r["side"]
        and abs(r["neighbor"] - target) < 0.055
        and r["hints"]["neighbor"][3] > 0.67
    ):
        target = 0.6 * target + 0.4 * r["neighbor"]
    if cand:
        h, s = max(cand, key=rank)
        if abs(h - target) < 0.05 and s > 0.18:
            return h, "local" if abs(h - old) < 0.055 else "reconstructed"
    return old, "unresolved"


def apply(rows, preds, limits, words, mode):
    out = [w.copy() for w in words]
    logs = []
    for r, p in zip(rows, preds):
        side, i = r["side"], r["index"]
        pos, action = choose(r, p, limits[side], mode)
        if (
            (pos - r["opposite"]) * (1 if side else -1) < 0.045
            or out[i]["end"] - pos < 0.045
            and not side
            or side
            and pos - out[i]["start"] < 0.045
        ):
            pos, action = r["prior"], "unresolved"
        out[i][KEYS[side]] = pos
        logs.append(
            dict(
                **{k: v for k, v in r.items() if k != "hints"},
                sample=round(pos * r["rate"]),
                decision=action,
                estimate=pos,
                identity=p[0],
                trust100=p[1],
                trust30=p[2],
                inferredShift=p[3],
                templateSimilarity=r["hints"]["template"][0],
                internalContinuity=r["hints"]["inside"][0],
            )
        )
    return out, logs


def calibrate(data):
    folds = {}
    for k in DEV:
        folds[k] = score_rows([data[h][:2] for h in DEV if h != k], data[k][0])
    trace = []
    for side in (0, 1):
        for limit in (0.0, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 1.0):
            old = []
            new = []
            for k in DEV:
                rows, targets, _, W = data[k]
                out, _ = apply(rows, folds[k], (limit, limit), W, "adaptive")
                for r, y in zip(rows[side::2], targets[side::2]):
                    if y is None:
                        continue
                    old.append(abs(r["prior"] - y))
                    new.append(abs(out[r["index"]][KEYS[side]] - y))
            a, b = np.array(old), np.array(new)
            failures = int((b > 0.1).sum())
            broken = int(((a <= 0.1) & (b > 0.1)).sum())
            severe = int(((a <= 0.2) & (b > 0.2)).sum())
            trace.append(
                dict(
                    side=side,
                    limit=limit,
                    failures=failures,
                    broken=broken,
                    severe=severe,
                    score=failures + 0.45 * broken + severe + 0.1 * np.sum(b > 0.2),
                )
            )
    limits = [
        min((r for r in trace if r["side"] == j), key=lambda q: q["score"])["limit"] for j in (0, 1)
    ]
    return dict(
        limits=limits, trace=trace, sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    )


def main():
    W = native()

    def prepare(k):
        rows = observe(k, W[k])
        return (rows, *attach(rows, W[k]), W[k])

    data = {k: prepare(k) for k in DEV}
    if sys.argv[1] == "fit":
        config = calibrate(data)
        dump("frozen", config)
        print(config, flush=True)
        return
    config = load("frozen")
    assert config["sha256"] == hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    data.update({k: prepare(k) for k in EVAL})
    stats = {}
    for label, keys in [("dev", DEV), ("evaluation", EVAL)]:
        tables = defaultdict(list)
        for k in keys:
            rows, targets, truth, words = data[k]
            train = [data[h][:2] for h in DEV if h != k]
            preds = score_rows(train, rows)
            for mode in (
                "adaptive",
                "template",
                "nearest",
                "unprotected",
                "regression",
                "noNeighbor",
                "noContinuity",
                "noSource",
                "noTemplates",
                "onsetOnly",
                "releaseOnly",
            ):
                exclusion = {
                    "noContinuity": ["contour", "inside"],
                    "noSource": ["source"],
                    "noTemplates": ["template"],
                }.get(mode)
                v = score_rows(train, rows, exclusion) if exclusion else preds
                limits = list(config["limits"])
                if mode == "onsetOnly":
                    limits[1] = 0
                if mode == "releaseOnly":
                    limits[0] = 0
                out, logs = apply(rows, v, limits, words, mode)
                if mode == "adaptive":
                    for r, y in zip(logs, targets):
                        r["reference"] = y
                    dump(k + "-decisions", logs)
                tables[mode].append((words, out, truth))
            print(k, flush=True)
        stats[label] = {mode: compare_words(table) for mode, table in tables.items()}
    dump("ownership", stats)


if __name__ == "__main__":
    main()
