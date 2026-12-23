"""Outer uncertainty search, original landmark support, and paired occurrence scores."""

from collections import defaultdict
import re, json
import numpy as np
from scipy.signal import find_peaks
from recovery import compare, lattice, reliable, refs
from continuity import inputs, measure, direct, D
from edges import distribution, dump


def candidates(w, t, p, sr, k):
    time = w[["start", "end"][k]]
    ids = np.flatnonzero(abs(t / sr - time) < 0.1)
    if len(ids) < 4:
        return []
    peaks = ids[find_peaks(p[ids, k], height=0.47, distance=7)[0]]

    def score(i):
        j = 8 if k == 0 else -8
        u, v = np.clip([i - j, i + j], 0, len(p) - 1)
        return float(p[i, k] + 0.22 * (p[u, 2] - p[v, 2]) - 2.25 * abs(t[i] / sr - time))

    return sorted([(score(i), float(t[i] / sr)) for i in peaks], reverse=True)


def proposal(w, t, p, sr, gated):
    if w.get("manual") or w.get("status") in (
        "manuallyLocked",
        "manuallyVerified",
        "deliberatelyUntimed",
    ):
        return w.copy()
    result = w.copy()
    for k, key in enumerate(("start", "end")):
        peaks = candidates(w, t, p, sr, k)
        if not peaks:
            continue
        support, pos = peaks[0]
        if gated and (support < 0.94 or (len(peaks) > 1 and support - peaks[1][0] < 0.16)):
            continue
        if support > 0.49:
            result[key] = pos
    return result if result["end"] - result["start"] >= 0.045 else w.copy()


def recover(w, t, x, p, sr):
    if w.get("manual") or w.get("status") in (
        "manuallyLocked",
        "manuallyVerified",
        "deliberatelyUntimed",
    ):
        return [], False
    fixed = proposal(w, t, p, sr, False)
    rows = lattice(fixed, t, x, p, sr)
    if not rows:
        return [], False
    links = [r.copy() for r in rows[0]["links"]]
    ok = reliable(rows)
    # Interpolate just a missing group beside a long observed one. Retain
    # only a local spectral maximum and explicitly mark both assignments.
    for i, link in enumerate(links):
        if link["span"] or not link["letters"]:
            continue
        options = []
        for j in (i - 1, i + 1):
            if not 0 <= j < len(links) or not links[j]["span"] or links[j].get("inferred"):
                continue
            a, b = links[j]["span"]
            if (b - a) < 0.075 * sr:
                continue
            mid = (a + b) / 2
            q = np.flatnonzero((abs(t - mid) < min(0.04 * sr, 0.27 * (b - a))))
            if len(q) < 3:
                continue
            raw = p[q, :2].max(1) + 0.03 * x[q, 35]
            for m in find_peaks(raw, height=0.37)[0]:
                options.append((raw[m], j, int(t[q[m]])))
        if options:
            score, j, z = max(options)
            a, b = links[j]["span"]
            links[min(i, j)]["span"] = [a, z]
            links[max(i, j)]["span"] = [z, b]
            for h in (i, j):
                links[h]["inferred"] = True
            ok = False
    return links, ok


def measure_links(links, word, seq, sr):
    errors = [None] * len(seq)
    cursor = count = 0
    for link in links:
        g = link["letters"]
        if g and link["span"]:
            count += 1
            groups = word.split("|")
            for i, letter in enumerate(groups):
                if cursor == len("".join(groups[:i])) and g == letter:
                    errors[i] = (np.array(link["span"]) / sr - seq[i][:2]) * 1000
        cursor += len(g)
    return errors, count


def main():
    stats = defaultdict(list)
    details = []
    for split in ("test", "hold"):
        for c in inputs(split):
            if c.group != "sing":
                continue
            t, x, _ = measure(c.x, c.sr)
            p = direct(x)
            offset = int(c.name.split(":")[1])
            actual = json.loads((D / (c.name[:4] + ".native.json")).read_text())["words"]
            for word, seq in refs(c):
                a, b = seq[0][0], seq[-1][1]
                w = dict(text=word.replace("|", ""), start=a, end=b)
                prior, _, edges = compare(w, t, x, p, c.sr)
                trials = {"oracle": (w, p), "shift": (dict(w, start=a + 0.04, end=b + 0.04), p)}
                if len(edges) > 1:
                    mask = p.copy()
                    mask[abs(t - edges[0]["span"][1]) < 0.025 * c.sr, :2] = 0
                    trials["missing"] = (w, mask)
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
                    dict(w, start=near[0]["start"] - offset, end=near[0]["end"] - offset)
                    if near
                    else None,
                    p,
                )
                if near:
                    actual.remove(near[0])
                for name, (u, v) in trials.items():
                    methods = compare(u, t, x, v, c.sr)[0] if u else {k: ([], False) for k in prior}
                    methods["local"] = recover(u, t, x, v, c.sr) if u else ([], False)
                    methods["selected"] = methods["local"] if methods["local"][1] else ([], False)
                    result = {}
                    for key, (links, ok) in methods.items():
                        errors, count = measure_links(links, word, seq, c.sr)
                        good = [bool(e is not None and max(abs(e)) <= 30) for e in errors]
                        result[key] = good
                        stats[split + "/" + name + "/" + key].append(
                            (errors, count, good, result["E9"])
                        )
                    details.append(
                        dict(
                            clip=c.name,
                            rate=c.sr,
                            word=word,
                            mode=name,
                            prior=u,
                            local=methods["local"],
                            correct=result,
                        )
                    )
    summary = {}
    for key, rows in stats.items():
        total = sum(len(r[0]) for r in rows)
        proposed = sum(r[1] for r in rows)
        errors = [e for row in rows for e in row[0] if e is not None]
        early = [good for _, count, good, _ in rows if count and len(good) >= 3 and not good[0]]
        summary[key] = dict(
            on=distribution([e[0] for e in errors], total, proposed),
            off=distribution([e[1] for e in errors], total, proposed),
            both=distribution([max(abs(e)) for e in errors], total, proposed),
            broken=sum(old and not new for _, _, g, h in rows for new, old in zip(g, h)),
            cascades=sum(
                bool(n) and any(not u and not v for u, v in zip(g, g[1:])) for _, n, g, _ in rows
            ),
            early=len(early),
            finalRecovered=sum(g[-1] for g in early),
        )
    dump("groups", summary)
    dump("links", details)
    for k, v in summary.items():
        print(
            k,
            *[v["both"][q] for q in ("reference", "proposals")],
            v["both"]["within"][30]["hits"],
            v["cascades"],
        )


if __name__ == "__main__":
    main()
