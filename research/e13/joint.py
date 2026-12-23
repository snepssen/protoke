"""Pairwise conditional empirical distributions over release and attack residuals."""

from pathlib import Path
import os, json, hashlib
import numpy as np
from sklearn.ensemble import ExtraTreesRegressor
from evidence import T, R, DEV, EVAL, features, native, track
from ownership import locked
from e5_score import norm

V = Path(os.environ["E13_DIR"])
Z = R / "benchmarks/2026-12-17-e12"


def load(p):
    return json.loads(Path(p).read_text())


def save(name, data):
    (V / (name + ".json")).write_text(
        json.dumps(data, indent=1, allow_nan=False, default=lambda v: v.tolist())
    )


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def rows(k):
    return load(Z / (k + "-decisions.json"))


def posterior(k):
    with np.load(R / f"runs/e5b/grapheme/{k}-lead-music-fp16.npz") as f:
        m = json.loads(str(f["meta"]))
        probs = np.exp(f["logprobs"].astype(float))
    times = m["frame0_master_s"] + m["frame_hop_s"] * (0.5 + np.arange(len(probs)))
    indices = {g: i for i, g in enumerate(m["labels"])}

    def at(s, letter):
        i, j = np.searchsorted(times, [s - 0.12, s + 0.12])
        if i >= j:
            return [0.0, 0.0, 0.0]
        x = probs[i:j, indices.get(letter, 2)]
        return [x.max(), times[i + np.argmax(x)] - s, probs[i:j, 1].max()]

    return at


def pair_inputs(k):
    f = features(k)
    ts = f["t"] / f["sr"]
    x, p, z, a, L, B = [f[key] for key in ("x", "p", "z", "a", "lead", "back")]
    w = native()[k]
    post = posterior(k)
    data = []
    logs = []
    # Only observation columns, never E12 fitted outputs or labels.
    raw = [
        {key: r[key] for key in ("prior", "phone", "word", "opposite", "physical", "usable")}
        for r in rows(k)
    ]
    for i, (l, r) in enumerate(zip(raw[1::2], raw[2::2])):
        e, s = l["prior"], r["prior"]
        geometry = [
            s - e,
            e - l["opposite"],
            r["opposite"] - s,
            s - l["opposite"],
            r["opposite"] - e,
        ]
        ctx = []
        spectral = []
        letters = []
        for j, q in enumerate([l, r]):
            name = norm(q["word"])
            u = q["prior"]
            ctx.extend(
                [len(name), w[i + j]["timing"] == "music-onset", w[i + j]["timing"] == "music-gap"]
            )
            ctx.extend(
                [
                    q["phone"] == c
                    for c in ("plosive", "nasal", "vowel", "glide", "fricative", "affricate")
                ]
            )
            letters.extend(post(u, (name[-1:] if j == 0 else name[:1])))
            h = int(np.searchsorted(ts, u).clip(0, len(ts) - 1))
            for d in (-30, -10, 0, 10, 30):
                c = min(len(ts) - 1, max(0, h + d))
                spectral.extend(
                    [
                        L[c],
                        L[c] - B[c],
                        x[c, 36],
                        x[c, 38],
                        x[c, 34],
                        x[c, 35],
                        x[c, -4],
                        x[c, -1],
                        p[c, 2],
                        p[c, 4],
                        z[c, 5],
                        *a[c],
                    ]
                )
        lo, hi = np.searchsorted(ts, [min(e, s) - 0.045, max(e, s) + 0.045])
        sl = slice(min(lo, len(ts) - 1), max(lo + 1, hi))
        contrast = L[sl] - B[sl]
        candidates = []
        for side in [1, 0]:
            h = sl.start + int(np.argmax(a[sl, side] - 0.8 * abs(ts[sl] - [e, s][1 - side])))
            candidates.append(
                dict(
                    sample=int(f["t"][h]),
                    edge=a[h, side],
                    frication=p[h, 4],
                    pause=p[h, 2],
                    voicing=x[h, -4],
                    continuity=z[h, 5],
                    leadMinusBack=L[h] - B[h],
                )
            )
            spectral.extend([ts[h] - e, ts[h] - s, a[h, side], p[h, 4], z[h, 5]])
        slopes = np.diff(L[sl])
        spectral.extend(
            [
                np.min(L[sl]),
                np.ptp(L[sl]),
                np.median(contrast),
                p[sl, 2].max(),
                p[sl, 4].max(),
                np.mean(z[sl, 5]),
                np.ptp(x[sl, 38]),
                np.mean(slopes < 0) if len(slopes) else 0,
            ]
        )
        flags = []
        if p[sl, 2].max() > 0.65:
            flags.append("pause or closure")
        if np.any((p[sl, 4] > 0.55) & (x[sl, -4] > 0)):
            flags.append("frication with voicing")
        if np.mean(x[sl, -4]) > 0.75 and np.max(x[sl, 35]) > 4:
            flags.append("voiced change")
        if np.min(L[sl]) < -55:
            flags.append("quiet")
        if len(slopes) and np.mean(slopes < 0) > 0.6 and L[sl][0] - L[sl][-1] > 9:
            flags.append("decay possible")
        lane = (
            "lead dominant"
            if np.median(contrast) > 6
            else "backing dominant"
            if np.median(contrast) < -6
            else "mixed or leakage"
        )
        data.append((geometry, ctx, spectral, letters))
        logs.append(dict(index=i, lane=lane, flags=flags, landmarks=candidates, rate=int(f["sr"])))
    return [np.array(v, float) for v in zip(*data)], logs


def labels(k):
    raw = rows(k)
    out = []
    for r, s in zip(raw[1::2], raw[2::2]):
        out.append(
            [
                q["reference"] - q["prior"]
                if q["reference"] is not None and q["usable"]
                else np.nan
                for q in (r, s)
            ]
        )
    return np.array(out)


def forest(data, train, test, groups=(0, 1, 2, 3)):
    def mat(k):
        return np.column_stack([data[k][0][i] for i in groups])

    x = np.vstack([mat(k) for k in train])
    q = mat(test)
    d = np.vstack([labels(k) for k in train])
    valid = np.isfinite(d)
    both = valid.all(1)
    gap = x[:, 0] + d[:, 1] - d[:, 0]
    y = np.column_stack(
        [
            np.nan_to_num(d).clip(-0.32, 0.32) * 6,
            valid * 0.65,
            both & (abs(gap) <= 0.035),
            both & (gap > 0.08),
            both & (gap < -0.01),
            abs(d) > 0.1,
        ]
    )
    model = ExtraTreesRegressor(
        n_estimators=128, random_state=1313, min_samples_leaf=7, max_features=0.6, n_jobs=1
    ).fit(x, y)
    # Each tree contributes a normalised distribution from the shared terminal node.
    weights = np.zeros((len(q), len(x)))
    for tree in model.estimators_:
        a = tree.apply(x)
        b = tree.apply(q)
        hit = a[None, :] == b[:, None]
        weights += hit / hit.sum(1, keepdims=True)
    weights /= len(model.estimators_)
    return weights, d, gap


def utility(delta, truth, w):
    err = np.abs(delta - truth)
    old = np.abs(truth)
    win = w @ ((old > 0.1) & (err <= 0.1))
    loss = w @ ((old <= 0.1) & (err > 0.1))
    large = w @ ((old <= 0.2) & (err > 0.2))
    return float(win - 2 * loss - 5 * large), dict(
        recover=win, loss=loss, severe=large, within100=w @ (err <= 0.1)
    )


def decide(k, data, train, groups=(0, 1, 2, 3)):
    weights, d, gap = forest(data, train, k, groups)
    raw = rows(k)
    diag = []
    for i, (l, r) in enumerate(zip(raw[1::2], raw[2::2])):
        w = weights[i]
        ok = np.isfinite(gap)
        mass = w[ok].sum()
        cond = w[ok] / max(1e-12, mass)
        g = gap[ok]
        pc = cond @ (abs(g) <= 0.035)
        rel = dict(
            overlap=cond @ (g < -0.01),
            touch=cond @ ((g >= -0.01) & (g <= 0.035)),
            brief=cond @ ((g > 0.035) & (g <= 0.15)),
            separated=cond @ (g > 0.15),
        )
        identity = w @ np.isfinite(d)
        prior = np.array([l["prior"], r["prior"]])
        # Joint L1 centre in boundary coordinates, shrunk toward the same transition only if contact is likely.
        med = []
        for j in (0, 1):
            ids = np.argsort(d[ok, j])
            med.append(
                d[ok, j][ids[np.searchsorted(np.cumsum(cond[ids]), 0.5).clip(0, len(ids) - 1)]]
                if mass
                else 0.0
            )
        est = prior + np.clip(med, -0.205, 0.205)
        pull = np.clip((pc - 0.55) / 0.4, 0, 1)
        target = est.copy()
        mismatch = est[1] - est[0] - 0.007
        target += pull * np.clip(mismatch, -0.12, 0.12) * np.array([0.8, -0.2])
        rec = dict(
            **data[k][1][i],
            relation=rel,
            contact=pc,
            pairMatch=mass,
            identities=identity,
            actions=[],
        )
        rec["landmarks"] = [dict(v) for v in rec["landmarks"]]
        for event in rec["landmarks"]:
            pos = event["sample"] / rec["rate"]
            near = abs(d + prior - pos) <= 0.030
            event["ownerMass"] = dict(
                leftOnly=w @ (near[:, 0] & ~near[:, 1]),
                rightOnly=w @ (near[:, 1] & ~near[:, 0]),
                shared=w @ near.all(1),
                unassigned=w @ ~near.any(1),
            )
        for j, (row, other) in enumerate(((l, r), (r, l))):
            shift = target[j] - prior[j]
            score, risk = utility(shift, d[:, j], w)
            delta = (
                np.clip(prior[1] - prior[0] - 0.007, -0.20, 0.20) if not j and pc >= 0.72 else 0.0
            )
            contact = utility(delta, d[:, j], w)[0]
            safe = (
                row["usable"]
                and other["usable"]
                and row["trust100"] < 0.90
                and row["identity"] >= 0.78
                and other["identity"] >= 0.78
                and mass >= 0.78
                and abs(prior[1] - prior[0]) < 0.52
            )
            rec["actions"].append(
                dict(
                    edge=["release", "attack"][j],
                    safe=safe,
                    prior=prior[j],
                    joint=shift,
                    contact=delta,
                    score=score,
                    contactScore=contact,
                    priorTrust=row["trust100"],
                    risk=risk,
                )
            )
        diag.append(rec)
    return diag


def resolve(words, proposals):
    out = [v.copy() for v in words]
    for idx, side, position in proposals:
        word = out[idx]
        if locked(word):
            continue
        a, b = (word["start"], position) if side else (position, word["end"])
        if b - a >= 0.045:
            word[["start", "end"][side]] = position
    return out


def apply(k, decisions, method, cuts=(-10, -10)):
    w = native()[k]
    raw = rows(k)
    moves = []
    if method == "native":
        return w
    if method in ("adaptive", "regression"):
        for row in raw:
            t = row["prior"]
            if method == "adaptive":
                t = row["estimate"]
            elif (
                row["usable"]
                and row["identity"] >= 0.67
                and row["trust100"] < 0.85
                and row["trust30"] <= 0.56
            ):
                t += row["inferredShift"]
            if (t - row["opposite"]) * (1 if row["side"] else -1) >= 0.045:
                moves.append((row["index"], row["side"], t))
    else:
        for pair in decisions:
            for j, a in enumerate(pair["actions"]):
                idx = pair["index"] + j
                side = 1 - j
                row = raw[2 * idx + side]
                t = a["prior"]
                if method == "oracle":
                    if row["reference"] is None:
                        continue
                    pool = [
                        t,
                        t + a["joint"],
                        t + a["contact"],
                        row["estimate"],
                        t + row["inferredShift"],
                        *[c[0] for c in row["candidates"]],
                    ]
                    t = min(pool, key=lambda p: abs(p - row["reference"]))
                else:
                    mode = "contact" if method == "contact" else "joint"
                    if (
                        not a["safe"]
                        or abs(a[mode]) < 0.012
                        or a["contactScore" if mode == "contact" else "score"] < cuts[side]
                    ):
                        continue
                    t += a[mode]
                moves.append((idx, side, t))
    return resolve(w, moves)
