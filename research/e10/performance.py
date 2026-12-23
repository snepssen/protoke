"""Reconcile tokens at the caller's scale. Authorship and display remain separate."""

from functools import lru_cache
import re
import numpy as np
from scipy.signal import resample
from features import spectrum, melbank
from songs import track
from samples import read
from continuity import save
from recovery import lattice
from songs import infer
from continuity import direct

LINES = [
    "Buzz-kaz-nath zanb bak-huh in ngyuu-ye-ning,",
    "ngyi-yu ngsosng zzkudh i-guu-yu u-ye-ning.",
    "Nkyi-ziz u-ko bik uk ya-wei zath-sha-sang,",
    "zing-yu ung lu-ki-yag kye-uyth u-sha-sang.",
]


def graph(authored, heard, scale):
    @lru_cache(None)
    def walk(i, k):
        if i == len(authored) and k == len(heard):
            return 0, []
        choices = []

        def arc(di, dk, cost, kind, ref=None):
            value, rest = walk(i + di, k + dk)
            choices.append(
                (
                    cost + value,
                    [
                        dict(
                            action=kind,
                            authored=ref,
                            performed=k if dk else None,
                            count=max(di, dk),
                            scale=scale,
                        )
                    ]
                    + rest,
                )
            )

        if i < len(authored):
            arc(1, 0, 1, "omit", i)
        if k < len(heard):
            arc(0, 1, 1, "insert" if heard[k] else "unidentified")
            if i < len(authored) and authored[i] == heard[k]:
                arc(1, 1, 0, "match", i)
            for a in range(i):
                for n in range(1, min(i - a, len(heard) - k) + 1):
                    if authored[a : a + n] != heard[k : k + n]:
                        break
                    arc(0, n, 0.34 + 0.04 * (i - a), "repeat", a)
        return min(choices, key=lambda z: z[0])

    return walk(0, 0)[1]


def acoustic(file):
    x, sr = read(file)
    hop = round(sr * 0.02)
    features = []
    for start in range(0, len(x), sr * 5):
        row = x[start : start + sr * 5]
        _, power = spectrum(row, sr, 40, np.arange(0, len(row), hop))
        features.append(np.log(power @ melbank(sr, (power.shape[1] - 1) * 2) + 1e-8))
    m = np.concatenate(features)
    m -= m.mean(1, keepdims=True)
    m -= m.mean(0)
    return m / np.maximum(np.linalg.norm(m, axis=1, keepdims=True), 0.001)


def search(m, template, span):
    # Normalised sliding template under five duration hypotheses.
    scores = np.full(len(m), -2.0)
    lengths = np.zeros(len(m))
    for scale in (0.8, 0.9, 1, 1.1, 1.2):
        n = round(len(template) * scale)
        y = resample(template, n)
        y /= np.maximum(np.linalg.norm(y, axis=1, keepdims=True), 0.001)
        v = np.zeros(len(m) - n + 1)
        for i, col in enumerate(y):
            v += m[i : i + len(v)] @ col / n
        lengths[: len(v)][v > scores[: len(v)]] = n
        scores[: len(v)] = np.maximum(scores[: len(v)], v)

    def best(lo, hi):
        j = lo + int(scores[lo:hi].argmax())
        return [j / 50, (j + lengths[j]) / 50, scores[j]]

    a, b = span
    hits = [best(0, len(scores)), best(b, b + 250)]
    scores[max(a - 180, 0) : b] = -2
    for _ in range(4):
        row = best(0, len(scores))
        hits.append(row)
        j = round(row[0] * 50)
        scores[max(0, j - 140) : j + 140] = -2
    return hits


def units(line):
    tokens = re.findall("ng|th|sh|[aeiou]+|[a-z]", line.lower())
    return [
        (
            g,
            "vowel"
            if g[0] in "aeiou"
            else "stop"
            if g in "pbtdkg"
            else "noise"
            if g in ("s", "z", "th", "sh", "h", "f")
            else "sonorant",
        )
        for g in tokens
    ]


def main():
    sources = track("08")["sources"]
    spans = [292.26, 295.2, 298.14, 301.12, 304.12]
    m = acoustic(sources["lead"]["path"])
    lines = [m[round(a * 50) : round(b * 50)] for a, b in zip(spans, spans[1:])]
    template = lines[-1]
    span = tuple(round(q * 50) for q in spans[-2:])
    hits = {
        k: search(m if k == "lead" else acoustic(r["path"]), template, span)
        for k, r in sources.items()
    }
    # A digital repeat is a positive control only.
    test = np.concatenate([m[: span[1]], template, m[span[1] :]])
    positive = search(test, template, span)[1]
    comparison = [np.mean(np.sum(resample(v, len(template)) * template, axis=1)) for v in lines]
    t, x, p, sr = infer(sources["lead"]["path"], 291, 15, direct)
    occurrences = []
    for i, line in enumerate(LINES):
        groups = units(line)
        variants = [
            ("literal", groups),
            ("collapse doubles", [g for j, g in enumerate(groups) if j == 0 or g != groups[j - 1]]),
        ]
        if variants[0][1] == variants[1][1]:
            variants.pop()
        paths = lattice(dict(text=line, start=spans[i], end=spans[i + 1]), t, x, p, sr, variants)
        occurrences.append(
            dict(
                line=i,
                span=[round(sr * v) for v in spans[i : i + 2]],
                basis="listening estimate",
                alternatives=paths,
            )
        )
    occurrences.append(dict(line=3, span=None, basis="user confirmed, time unresolved"))
    save(
        "chant.json",
        dict(
            rate=sr,
            authored=LINES,
            performed=occurrences,
            graph=graph(LINES, LINES + [LINES[-1]], "line"),
            display="authored",
            matches=hits,
            selfTest=positive,
            controls=comparison,
        ),
    )


if __name__ == "__main__":
    main()
