"""Soft-anchor segment lattice. All positions are samples. Inputs are never modified."""

import json, re, hashlib
from functools import lru_cache
import numpy as np
from scipy.signal import find_peaks
from alignment import paths, align
from audit import LEX
from songs import native, track, infer
from features import OUT
from continuity import D, direct, inputs, measure, save


def lattice(w, t, x, p, sr, custom=None):
    if (
        w.get("manual")
        or w.get("status") in ("manuallyVerified", "manuallyLocked", "deliberatelyUntimed")
        or w.get("start") is None
        or w.get("end") is None
    ):
        return []
    a, b = [round(w[k] * sr) for k in ("start", "end")]
    if b - a < 0.045 * sr or a < t[0] or b > t[-1] + t[1] - t[0]:
        return []
    lo, hi = np.searchsorted(t, [a, b])
    ts = t[lo:hi]
    z = p[lo:hi]
    v = x[lo:hi, -4]
    # Build anchors before consulting spelling. A separate transition detector
    # supplies local alternatives even if the opening boundary peak is absent.
    edge = z[:, :2].max(1)
    j = np.arange(len(v))
    left = (j - 8).clip(0)
    right = (j + 8).clip(max=len(v) - 1)
    change = np.maximum.reduce(
        [abs(z[left, k] - z[right, k]) for k in (2, 4)]
        + [0.65 * abs(v[left] - v[right]), np.minimum(1, x[lo:hi, 35] / 12)]
    )
    strength = 0.72 * edge + 0.28 * change

    def local(q, h):
        return [
            i
            for i in find_peaks(q, height=h, distance=10)[0]
            if min(ts[i] - a, b - ts[i]) >= 0.021 * sr
        ]

    anchors = local(edge, 0.5)
    options = anchors.copy()
    for i in sorted(local(strength, 0.18), key=lambda i: -strength[i]):
        if all(abs(ts[i] - ts[r]) > 0.024 * sr for r in options):
            options.append(i)
    if len(options) > (100 if custom else 32):
        return []
    bounds = [a, *[int(ts[i]) for i in sorted(options)], b]
    cut = [0, *sorted(options), len(v)]
    evidence = [1.0, *[float(strength[i]) for i in sorted(options)], 1.0]
    origin = ["prior", *["peak" if i in anchors else "secondary" for i in sorted(options)], "prior"]
    n = len(bounds) - 1

    @lru_cache(None)
    def interval(k, l, kind):
        region = slice(cut[k], cut[l])
        voice, noise, gap = [float(r[region].mean()) for r in (v, z[:, 4], z[:, 2])]
        fit = {
            "noise": noise,
            "stop": max(gap, 0.7 * (1 - voice)),
            "sonorant": voice * (1 - noise),
            "vowel": voice * (1 - noise) * (1 - gap),
        }[kind]
        duration = (bounds[l] - bounds[k]) / sr
        typical = {"noise": 0.10, "stop": 0.07, "sonorant": 0.095, "vowel": 0.17}[kind]
        length = 0.16 * min(4, np.log(duration / typical) ** 2)
        boundary = 0.95 * (evidence[k] - 0.45) - sum(max(0, r - 0.36) for r in evidence[k + 1 : l])
        return (1.45 * fit - 0.55 + boundary - length, fit, boundary)

    results = []
    for label, groups in custom or paths(w["text"]):
        # Edges are shared by both directional passes. Reverse suffix costs
        # prevent an early greedy choice from displacing the rest of the word.
        @lru_cache(None)
        def arcs(i, k):
            out = []

            def add(di, dk, cost, letters, kind, fit=0.0, edge=0.0):
                out.append(
                    (
                        i + di,
                        k + dk,
                        cost,
                        dict(
                            group=i,
                            letters=letters,
                            kind=kind,
                            span=bounds[k : k + 1] + [bounds[k + dk]] if dk else None,
                            fit=fit,
                            edge=edge,
                            left=origin[k],
                            strength=evidence[k],
                        ),
                    )
                )

            if k < n:
                add(0, 1, -0.82, "", "unknown")
            if i < len(groups):
                g, kind = groups[i]
                add(1, 0, -1.45, g, "missing")
                for l in range(k + 1, min(n, k + 7) + 1):
                    cost, fit, edge = interval(k, l, kind)
                    add(1, l - k, cost, g, kind, fit, edge)
            return out

        @lru_cache(None)
        def backward(i, k):
            if (i, k) == (len(groups), n):
                return 0.0
            return max(c + backward(u, v) for u, v, c, _ in arcs(i, k))

        best = backward(0, 0)
        front = {(0, 0): [(0.0, [])]}
        for i in range(len(groups) + 1):
            for k in range(n + 1):
                for score, links in front.get((i, k), []):
                    for u, r, c, link in arcs(i, k):
                        if score + c + backward(u, r) < best - 2:
                            continue
                        values = front.setdefault((u, r), [])
                        values.append((score + c, links + [link]))
                        values.sort(key=lambda z: -z[0])
                        del values[2:]
        finals = front[len(groups), n]
        assert abs(finals[0][0] - best) < 1e-5
        results.extend(dict(path=label, score=score, links=links) for score, links in finals)
    return sorted(results, key=lambda z: -z["score"])[:2]


def reliable(rows):
    if not rows:
        return False
    links = rows[0]["links"]
    return (
        len(links) > 1
        and all(r["fit"] > 0.55 and r["strength"] > 0.64 for r in links)
        and (len(rows) == 1 or rows[0]["score"] - rows[1]["score"] > 0.6)
    )


def refs(c):
    name, offset = c.name.split(":")
    base = next(f for f in (D, OUT) if (f / "input" / (name + ".txt")).exists())
    seq = []
    for line in (base / "input" / (name + ".txt")).read_text().splitlines():
        a, b, g = line.split()[:3]
        if g not in ("sp", "sil"):
            seq.append((float(a) - int(offset), float(b) - int(offset), g))
            continue
        word = LEX.get(" ".join(r[2] for r in seq))
        if word and seq[0][0] >= 0 and seq[-1][1] <= len(c.x) / c.sr:
            yield word, seq
        seq = []


def compare(w, t, x, p, sr):
    old = align(w, t, x, p, sr, direct.h)
    edges = old.get("observations", [])
    orig = []
    if old.get("hypotheses"):
        for link in old["hypotheses"][0]["links"]:
            ids = link["indices"]
            orig.append(
                dict(
                    letters=link["letters"],
                    span=[int(edges[ids[0]]["span"][0]), int(edges[ids[-1]]["span"][1])]
                    if ids
                    else None,
                )
            )
    new = lattice(w, t, x, p, sr)
    return (
        dict(
            E9=(orig, old["level"] == "group candidate"),
            anchor=(new[0]["links"] if new else [], reliable(new)),
        ),
        new,
        edges,
    )


def evaluate():
    stats = {}
    records = []
    for split in ("test", "hold"):
        for c in inputs(split):
            if c.group != "sing":
                continue
            references = list(refs(c))
            if not references:
                continue
            t, x, _ = measure(c.x, c.sr)
            p = direct(x)
            offset = int(c.name.split(":")[1])
            actual = json.loads((D / (c.name[:4] + ".native.json")).read_text())["words"]
            for word, seq in references:
                a, b = seq[0][0], seq[-1][1]
                w = dict(text=word.replace("|", ""), start=a, end=b)
                result, alternatives, edges = compare(w, t, x, p, c.sr)
                records.append(
                    dict(
                        clip=c.name,
                        start=a,
                        rate=c.sr,
                        word=word,
                        original=result["E9"][0],
                        paths=alternatives,
                    )
                )
                trials = {"oracle": result}
                if len(edges) > 1:
                    altered = p.copy()
                    altered[abs(t - edges[0]["span"][1]) < 0.025 * c.sr, :2] = 0
                    trials["missing"] = compare(w, t, x, altered, c.sr)[0]
                if b + 0.04 <= 5:
                    trials["shift"] = compare(dict(w, start=a + 0.04, end=b + 0.04), t, x, p, c.sr)[
                        0
                    ]
                near = sorted(
                    (
                        r
                        for r in actual
                        if re.sub("[^a-z]", "", r["text"].lower()) == w["text"]
                        and abs(r["start"] - offset - a) < 0.5
                    ),
                    key=lambda r: abs(r["start"] - offset - a),
                )
                trials["native"] = (
                    compare(
                        dict(w, start=near[0]["start"] - offset, end=near[0]["end"] - offset),
                        t,
                        x,
                        p,
                        c.sr,
                    )[0]
                    if near
                    else {k: ([], False) for k in result}
                )
                if near:
                    actual.remove(near[0])
                for mode, methods in trials.items():
                    for method, (links, ok) in methods.items():
                        key = "/".join([split, mode, method])
                        s = stats.setdefault(
                            key,
                            dict(
                                words=0,
                                matched=0,
                                n=0,
                                proposed=0,
                                good=0,
                                cascades=0,
                                early=0,
                                recovered=0,
                                selected=0,
                                hits=0,
                            ),
                        )
                        s["words"] += 1
                        s["matched"] += int(mode != "native" or bool(near))
                        valid = [False] * len(seq)
                        cursor = count = 0
                        for link in links:
                            g = link["letters"]
                            if g and link["span"]:
                                count += 1
                                for i, letters in enumerate(word.split("|")):
                                    if cursor == len("".join(word.split("|")[:i])) and letters == g:
                                        valid[i] = bool(
                                            max(abs(np.array(link["span"]) / c.sr - seq[i][:2]))
                                            <= 0.03
                                        )
                            cursor += len(g)
                        s["n"] += len(seq)
                        s["good"] += sum(valid)
                        s["proposed"] += count
                        if ok:
                            s["selected"] += count
                            s["hits"] += sum(valid)
                        if count:
                            s["cascades"] += int(
                                any(not u and not v for u, v in zip(valid, valid[1:]))
                            )
                            if len(seq) >= 3 and not valid[0]:
                                s["early"] += 1
                                s["recovered"] += int(valid[-1])
                        if mode == "oracle":
                            records[-1][method] = valid
    save("paths.json", records)
    save("alignment.json", stats)


def coverage():
    source = native()

    def digest():
        return hashlib.sha256(json.dumps(source, sort_keys=True).encode()).hexdigest()

    before = digest()
    rows = {}
    for k, W in source.items():
        a = track(k)
        t, x, p, sr = infer(a["sources"]["lead"]["path"], a["start"], a["duration"], direct)
        rows[k] = [len(W), sum(reliable(lattice(w, t, x, p, sr)) for w in W)]
    assert digest() == before and source == native()
    save("coverage.json", dict(wordHash=before, songs=rows))


if __name__ == "__main__":
    coverage()
    evaluate()
