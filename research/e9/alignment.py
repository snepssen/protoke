"""Small English spelling lattice over observed regions. This module never writes timing."""

import re
from functools import lru_cache
import numpy as np
from scipy.signal import find_peaks


def protect(t, x, probs, s, h, sr):
    out = probs[:, :2].copy()
    sustained = (x[:, -4] > 0.5) & (probs[:, 2] < 0.2) & (probs[:, 4] < 0.25)
    from scipy.ndimage import maximum_filter1d, minimum_filter1d

    support = maximum_filter1d(s.max(1), size=2 * round(0.018 * sr / t[1]) + 1)
    out[
        (minimum_filter1d(sustained.astype(int), size=2 * round(0.03 * sr / t[1]) + 1) > 0)
        & (support < h)
    ] = 0
    return out


def refine(w, clock, prob, threshold):
    """Propose each direction from the same immutable prior. Never impose a neighbour fence."""
    if w.get("manual") or w.get("status") in (
        "manuallyVerified",
        "manuallyLocked",
        "deliberatelyUntimed",
    ):
        return w.copy()
    new = w.copy()
    for k, key in enumerate(["start", "end"]):
        i = np.flatnonzero(abs(clock - w[key]) <= 0.09)
        if len(i) < 4:
            continue
        j = i[1:-1]
        j = j[
            (prob[j, k] >= max(0.76, threshold))
            & (prob[j, k] > prob[j - 1, k])
            & (prob[j, k] >= prob[j + 1, k])
        ]
        if not len(j):
            continue
        step = 1 if k == 0 else -1
        radius = round(0.028 / (clock[1] - clock[0]))
        before = prob[np.clip(j - step * radius, 0, len(clock) - 1), 2]
        after = prob[np.clip(j + step * radius, 0, len(clock) - 1), 2]
        confidence = prob[j, k] + 0.32 * (before - after) - 3 * abs(clock[j] - w[key])
        rank = confidence.argsort()[::-1]
        if confidence[rank[0]] < 0.88 or (
            len(rank) > 1 and confidence[rank[0]] - confidence[rank[1]] < 0.12
        ):
            continue
        target = float(clock[j[rank[0]]])
        if (k == 1 and w["start"] + 0.05 < target) or (k == 0 and target < w["end"] - 0.05):
            new[key] = target
    return new if new["end"] - new["start"] >= 0.05 else w.copy()


def paths(text):
    text = text.lower().strip(".,?!")
    if not re.fullmatch("[a-z]+", text) or len(text) > 16:
        return []
    tokens = re.findall("tch|sh|ch|th|ng|ph|wh|ck|[aeiouy]+|.", text)

    def kind(g):
        if g[0] in "aeiouy":
            return "vowel"
        if g in ("sh", "ch", "tch", "s", "z", "th", "ph", "f", "v", "h"):
            return "noise"
        if g in ("ng", "n", "m", "l", "r", "w"):
            return "sonorant"
        return "stop"

    full = [(g, kind(g)) for g in tokens]
    out = [("spelling", full)]
    if text == "and":
        out.extend(
            [("reduced", [("and", "sonorant")]), ("elided d", [("a", "vowel"), ("nd", "sonorant")])]
        )
    if text == "the":
        out.append(("stop variant", [("th", "stop"), ("e", "vowel")]))
    if text.endswith("e") and len(full) > 2 and full[-1][0] == "e":
        out.append(("silent e", full[:-2] + [(full[-2][0] + "e", full[-2][1])]))
    return out


def align(w, t, x, p, sr, threshold):
    if w.get("start") is None or w.get("end") is None:
        return dict(text=w["text"], prior=None, level="untimed", automatic=False)
    a, b = round(sr * w["start"]), round(sr * w["end"])
    original = dict(text=w["text"], prior=[a, b], level="word", automatic=False)
    if w.get("manual") or w.get("status") in (
        "manuallyVerified",
        "manuallyLocked",
        "deliberatelyUntimed",
    ):
        return original
    if a < t[0] or b > t[-1] + (t[1] - t[0]):
        return original
    ids = np.flatnonzero((t >= a) & (t < b))
    if len(ids) < 4:
        return original
    z = p[ids]
    transition = np.maximum(z[:, 0], z[:, 1])
    j = find_peaks(transition, height=threshold, distance=max(1, 0.03 * sr / (t[1] - t[0])))[0]
    j = j[(t[ids[j]] - a > 0.022 * sr) & (b - t[ids[j]] > 0.022 * sr)]
    if len(j) > 20:
        return dict(original, level="unsupported")
    regions = []
    bounds = [a, *t[ids[j]], b]
    for left, right in zip(bounds, bounds[1:]):
        ix = ids[(t[ids] >= left) & (t[ids] < right)]
        if len(ix) == 0:
            return original
        voiced = float(x[ix, -4].mean())
        noise = float(p[ix, 4].mean())
        gap = float(p[ix, 2].mean())
        regions.append(
            dict(
                span=[left, right],
                voicedFraction=voiced,
                frication=noise,
                pause=gap,
                repeat=float(p[ix, 3].max()),
                edgeScore=float(max(p[ix[0], :2])),
            )
        )
    original.update(
        observations=regions,
        edgeIntervals=[
            [int(t[ids[i]] - round(0.03 * sr)), int(t[ids[i]] + round(0.03 * sr))] for i in j
        ],
    )
    # Dynamic programming. A segment may stay unknown, units can be skipped, or several
    # observations can support one group. Merged spellings are explicit alternative paths.
    hypotheses = []
    for label, groups in paths(w["text"]):

        @lru_cache(None)
        def solve(i, k):
            if k == len(regions):
                return -1.2 * (len(groups) - i), [
                    dict(letters=g, kind="unsupported", indices=[], score=-1.2)
                    for g, _ in groups[i:]
                ]

            def advance(di, dk, value, letters, kind):
                tail, links = solve(i + di, k + dk)
                return value + tail, [
                    dict(letters=letters, kind=kind, indices=list(range(k, k + dk)), score=value)
                ] + links

            options = [advance(0, 1, -0.65, "", "unknown")]
            if i < len(groups):
                g, kind = groups[i]
                options.append(advance(1, 0, -1.2, g, "unsupported"))
                for n in range(1, min(4, len(regions) - k) + 1):
                    values = []
                    for r in regions[k : k + n]:
                        v = r["voicedFraction"]
                        f = r["frication"]
                        q = r["pause"]
                        values.append(
                            {
                                "noise": f,
                                "stop": max(q, 0.65 * (1 - v)),
                                "sonorant": v * (1 - f),
                                "vowel": v * (1 - f) * (1 - q),
                            }[kind]
                        )
                    options.append(
                        advance(1, n, 2 * np.mean(values) - 0.7 - 0.18 * (n - 1), g, kind)
                    )
            return max(options, key=lambda pair: pair[0])

        score, links = solve(0, 0)
        hypotheses.append(dict(path=label, score=score, links=links))
    hypotheses.sort(key=lambda y: -y["score"])
    original["hypotheses"] = hypotheses
    if not hypotheses:
        return dict(original, level="unidentified")
    best = hypotheses[0]["links"]
    if (
        len(j)
        and all(link["score"] > 0.4 for link in best)
        and min(transition[j]) > 0.75
        and len(best) > 1
    ):
        original["level"] = "group candidate"
    elif sum(link["kind"] == "vowel" and link["score"] > 0.6 for link in best) == 1:
        original["level"] = "possible syllable"
    return original
