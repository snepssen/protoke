"""One-to-one timing scores. No centred oracle search."""

from scipy.optimize import linear_sum_assignment
import numpy as np
from samples import VOWELS, FRIC
from features import peaks


def match(pred, truth, tol):
    dist = abs(np.subtract.outer(pred, truth))
    i, j = linear_sum_assignment(np.where(dist <= tol, dist, (max(dist.shape) + 1) * (tol + 1)))
    ok = dist[i, j] <= tol
    return i[ok], j[ok]


def detect(clip, t, scores, threshold):
    ids = peaks(scores, threshold, (t[1] - t[0]) / clip.sr)
    return [t[i[(t[i] > 0.025 * clip.sr) & (t[i] < len(clip.x) - 0.025 * clip.sr)]] for i in ids]


def ratio(a, b):
    return float(a / b) if b else None


def score(rows, ms):
    out = {}
    for k, key in enumerate(["on", "off"]):
        errors = []
        total = found = fr = fh = tr = th = 0
        for c, p in rows:
            ref = c.edges()[k]
            i, j = match(p[k], ref, c.sr * ms / 1000)
            errors.extend((p[k][i] - ref[j]) * 1000 / c.sr)
            total += len(ref)
            found += len(p[k])
            for a, b, phone in c.events:
                point = (a, b)[k]
                if point not in ref:
                    continue
                if phone in FRIC:
                    fr += 1
                    fh += int(point in ref[j])
                if phone == "repeat":
                    tr += 1
                    th += int(point in ref[j])
        e = np.abs(errors)
        n = len(e)
        out[key] = dict(
            n=total,
            proposed=found,
            hit=n,
            miss=total - n,
            p=ratio(n, found),
            r=ratio(n, total),
            f1=ratio(2 * n, found + total),
            median=float(np.median(e)) if n else None,
            p90=float(np.percentile(e, 90)) if n else None,
            bias=float(np.mean(errors)) if n else None,
            fricativeN=fr,
            fricativeRecall=ratio(fh, fr),
            repeatN=tr,
            repeatRecall=ratio(th, tr),
        )
    split = long = 0
    for c, p in rows:
        for a, b, phone in c.events:
            a = max(a, 0)
            b = min(b, len(c.x))
            if phone in VOWELS and b - a >= 0.35 * c.sr:
                long += 1
                split += int(any(np.any((v > a + 0.05 * c.sr) & (v < b - 0.05 * c.sr)) for v in p))
    out.update(splits=split, vowels=long, splitRate=ratio(split, long))
    return out


def metrics(rows):
    return {
        str(ms): score(rows, ms)
        for ms in ([5, 10, 20] if rows[0][0].group == "digital" else [30, 50])
    }


def quality(s):
    return sum(s[k]["f1"] or 0 for k in ["on", "off"]) / 2


def tune(rows, thresholds):
    def trial(h):
        r = [(c, detect(c, t, s, h)) for c, t, s in rows]
        return 0.7 * quality(
            score([(c, p) for c, p in r if c.group == "sing"], 30)
        ) + 0.3 * quality(score([(c, p) for c, p in r if c.group == "digital"], 10))

    return float(max(thresholds, key=trial))


def evaluate(rows, h):
    groups = {}
    for c, t, s in rows:
        for key in {c.group, c.name.split(":")[0] if c.group in ("read", "sing") else c.group}:
            groups.setdefault(key, []).append((c, detect(c, t, s, h)))
    return {key: metrics(v) for key, v in groups.items()}


if __name__ == "__main__":
    from samples import clips
    from features import CFG, dump, measure

    dev = list(clips("dev"))
    result = {}
    for w in [[x] for x in CFG["windowsMs"]] + [CFG["modelMs"]]:
        rows = []
        for c in dev:
            t, _, s = measure(c.x, c.sr, w)
            rows.append((c, t, s))
        h = tune(rows, np.arange(0.75, 13, 0.5))
        r = evaluate(rows, h)
        result[str(w)] = dict(threshold=h, metrics=r)
        print(
            w,
            h,
            quality(r["sing"]["30"]),
            quality(r["digital"]["10"]),
            r["sing"]["30"]["splitRate"],
            flush=True,
        )
    dump("pilot.json", result)
