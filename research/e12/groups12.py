"""Small spelling experiment on the same E10 inventory, identities and perturbations."""

from collections import defaultdict
import numpy as np
from evidence import dump, load
from recovery import refs, compare, lattice, reliable
from local import measure_links, proposal, recover
from alignment import paths
from continuity import inputs, direct, measure
from edges import distribution
from samples import VOWELS, FRIC, PAUSE
import sys

PRIOR = dict(vowel=0.17, noise=0.10, sonorant=0.095, stop=0.07)


def strength(t, p, sr, time, side):
    ind = np.flatnonzero(abs(t / sr - time) < 0.015)
    return float(p[ind, side].max()) if len(ind) else 0.0


def calibrate():
    durations = defaultdict(list)
    votes = []
    for c in inputs("dev"):
        if c.group != "sing":
            continue
        t, x, _ = measure(c.x, c.sr)
        p = direct(x)
        for a, b, phone in c.events:
            if phone in PAUSE or a < 0 or b > len(c.x):
                continue
            kind = (
                "vowel"
                if phone in VOWELS
                else "noise"
                if phone in FRIC
                else "sonorant"
                if phone in "m n ng l r w y".split()
                else "stop"
            )
            durations[kind].append((b - a) / c.sr)
            for k, v in enumerate((a, b)):
                for shift in (-0.04, 0, 0.04):
                    q = v / c.sr + shift
                    if q < 0.1 or q > 4.9:
                        continue
                    w = dict(start=q if not k else q - 0.25, end=q if k else q + 0.25)
                    u = proposal(w, t, p, c.sr, False)[("start", "end")[k]]
                    votes.append(
                        (k, strength(t, p, c.sr, q, k), shift == 0, abs(u - v / c.sr) <= 0.03)
                    )
    choices = []
    for k in range(2):
        grid = []
        for cutoff in np.arange(0.1, 0.96, 0.05):
            correct = sum(
                old if value >= cutoff else new for side, value, old, new in votes if side == k
            )
            grid.append((correct, round(float(cutoff), 2)))
        choices.append(max(grid)[1])
    dump(
        "group-fit",
        dict(
            durations={k: float(np.median(v)) for k, v in durations.items()},
            cutoffs=choices,
            n=len(votes),
        ),
    )


def interpolate(w, sr, duration, t, p, snap=0):
    options = paths(w["text"])
    if not options:
        return []
    units = options[0][1]
    d = np.array([duration.get(kind, 1.0) for g, kind in units])
    bounds = np.rint(
        sr * (w["start"] + np.r_[0, np.cumsum(d / d.sum())] * (w["end"] - w["start"]))
    ).astype(int)
    origin = ["prior"] + ["inferred"] * (len(units) - 1)
    if snap:
        for i in range(1, len(units)) if snap > 0 else reversed(range(1, len(units))):
            q = np.flatnonzero(
                (abs(t - bounds[i]) < 0.055 * sr)
                & (t > bounds[i - 1] + 0.014 * sr)
                & (t < bounds[i + 1] - 0.014 * sr)
            )
            if len(q):
                h = q[np.argmax(p[q, :2].max(1) - 3 * abs(t[q] - bounds[i]) / sr)]
                if p[h, :2].max() > 0.42:
                    bounds[i] = t[h]
                    origin[i] = "peak near inferred"
    return [
        dict(letters=g, kind=kind, span=bounds[i : i + 2].tolist(), left=origin[i], inferred=True)
        for i, (g, kind) in enumerate(units)
    ]


def agree(a, b, sr):
    return len(a) == len(b) > 0 and all(
        i["letters"] == j["letters"]
        and i["span"]
        and j["span"]
        and max(abs(np.array(i["span"]) - j["span"])) <= 0.018 * sr
        for i, j in zip(a, b)
    )


def alternatives(w, t, x, p, sr, config):
    base, _, _ = compare(w, t, x, p, sr)
    e9 = base["E9"][0]
    e10 = base["anchor"][0]
    e11 = recover(w, t, x, p, sr)[0]
    q = proposal(w, t, p, sr, False)
    trust = []
    for j, key in enumerate(("start", "end")):
        trust.append(strength(t, p, sr, w[key], j) >= config["cutoffs"][j])
        if trust[-1]:
            q[key] = w[key]
    if q["end"] - q["start"] < 0.045:
        q = w
    paths12 = lattice(q, t, x, p, sr)
    joint = paths12[0]["links"] if paths12 else []
    # Compare paths in the same spelling coordinates. Require another method to agree.
    consensus = any(agree(joint, a, sr) for a in (e9, e10) if a is not joint)
    chosen = joint if reliable(paths12) and consensus and agree(joint, e9, sr) else []
    d = config["durations"]
    left = interpolate(q, sr, d, t, p, 1)
    right = interpolate(q, sr, d, t, p, -1)
    return dict(
        E9=e9,
        E10=e10,
        E11=e11,
        trust=joint,
        selected=chosen,
        uniform=interpolate(w, sr, {}, t, p),
        pronunciation=interpolate(w, sr, PRIOR, t, p),
        learned=interpolate(w, sr, d, t, p),
        forward=left,
        backward=right,
        bothDirections=left if agree(left, right, sr) else [],
    ), trust


def evaluate():
    config = load("group-fit")
    details = []
    stats = defaultdict(list)
    prior = load("replay/links")
    cache = defaultdict(list)
    for row in prior:
        cache[row["clip"]].append(row)
    for split in ("test", "hold"):
        for c in inputs(split):
            if c.name not in cache:
                continue
            t, x, _ = measure(c.x, c.sr)
            p = direct(x)
            cases = iter(cache[c.name])
            for word, seq in refs(c):
                w = dict(text=word.replace("|", ""), start=seq[0][0], end=seq[-1][1])
                edges = compare(w, t, x, p, c.sr)[2]
                for mode in ("oracle", "shift", "missing", "native"):
                    if mode == "missing" and len(edges) < 2:
                        continue
                    row = next(cases)
                    assert row["mode"] == mode and row["word"] == word
                    scores = p.copy()
                    if mode == "missing":
                        scores[abs(t - edges[0]["span"][1]) < 0.025 * c.sr, :2] = 0
                    if row["prior"]:
                        alt, trusted = alternatives(row["prior"], t, x, scores, c.sr, config)
                    else:
                        alt = {
                            k: []
                            for k in (
                                "E9",
                                "E10",
                                "E11",
                                "trust",
                                "selected",
                                "uniform",
                                "pronunciation",
                                "learned",
                                "forward",
                                "backward",
                                "bothDirections",
                            )
                        }
                        trusted = []
                    ok = {}
                    for key, v in alt.items():
                        errors, count = measure_links(v, word, seq, c.sr)
                        good = [bool(e is not None and max(abs(e)) <= 30) for e in errors]
                        stats[f"{split}/{mode}/{key}"].append((errors, count, good))
                        ok[key] = good
                    assert ok["E11"] == row["correct"]["local"]
                    oracle = max(sum(ok[k]) for k in ("E9", "E10", "E11"))
                    details.append(
                        dict(
                            split=split,
                            clip=c.name,
                            rate=c.sr,
                            mode=mode,
                            word=word,
                            prior=row["prior"],
                            trust=trusted,
                            alternatives=alt,
                            good=ok,
                            retrospectiveUpper=oracle,
                        )
                    )
            assert next(cases, None) is None
    results = {}
    for k, rows in stats.items():
        total = sum(len(r[0]) for r in rows)
        count = sum(r[1] for r in rows)
        err = [e for r in rows for e in r[0] if e is not None]
        results[k] = dict(
            on=distribution([e[0] for e in err], total, count),
            off=distribution([e[1] for e in err], total, count),
            both=distribution([max(abs(e)) for e in err], total, count),
            missThenRecover=sum(not g[0] and g[-1] for _, _, g in rows),
        )
    dump("groups", results)
    dump("alternatives", details)
    for mode in ("oracle", "shift", "missing", "native"):
        print(
            mode,
            {
                k.split("/")[-1]: r["both"]["within"][30]["hits"]
                for k, r in results.items()
                if k.startswith("hold/" + mode + "/")
            },
            sum(
                d["retrospectiveUpper"]
                for d in details
                if d["mode"] == mode and d["split"] == "hold"
            ),
        )


if __name__ == "__main__":
    if sys.argv[1] == "fit":
        calibrate()
    else:
        evaluate()
