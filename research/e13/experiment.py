"""Development-only choice, then locked retrospective evaluation."""

import sys, time, resource
import numpy as np
from joint import (
    V,
    Z,
    R,
    DEV,
    EVAL,
    load,
    save,
    sha,
    rows,
    pair_inputs,
    decide,
    apply,
    native,
    track,
)
from songs11 import compare_words
import e4_reconcile as e4
from functools import lru_cache

cuts = [
    -0.25,
    -0.1,
    0.0,
    0.025,
    0.05,
    0.075,
    0.1,
    0.125,
    0.15,
    0.175,
    0.2,
    0.25,
    0.3,
    0.35,
    0.4,
    0.5,
    0.65,
    2.0,
]


@lru_cache(None)
def source(k):
    return rows(k)


def audit(keys, outs, method, full=False):
    n = np.zeros((2, 9), int)
    loss = []
    errors = [[], []]
    fix = 0
    for k in keys:
        orig = source(k)
        for i, word in enumerate(outs[k]):
            was = now = False
            for side, key in enumerate(("start", "end")):
                row = orig[2 * i + side]
                t = word[key]
                ref = row["reference"]
                moved = t != row["prior"]
                n[side, 0] += 1
                n[side, 1] += moved
                if ref is None:
                    continue
                u, v = abs(row["prior"] - ref), abs(t - ref)
                was |= u > 0.1
                now |= v > 0.1
                broken = [ms for ms in (10, 20, 30, 50, 100, 200, 500) if u <= ms / 1000 < v]
                if broken and full:
                    loss.append(
                        dict(
                            method=method,
                            song=k,
                            index=i,
                            word=word["text"],
                            side=key,
                            broken=broken,
                            prior=row["prior"],
                            estimate=t,
                            reference=ref,
                        )
                    )
                n[side, 2:] += [
                    u <= 0.1,
                    v < u,
                    v > u,
                    100 in broken,
                    200 in broken,
                    500 in broken,
                    u > 0.1 >= v,
                ]
                errors[side].append(v * 1000)
            fix += int(now) - int(was)
    report = dict(deltaFix=fix)
    for j, s in enumerate(("start", "end")):
        total, moved, good, better, worse, broken, severe, cat, rescued = n[j]
        report[s] = dict(
            total=total,
            moved=moved,
            unchanged=total - moved,
            coverage=moved / total,
            scored=len(errors[j]),
            better=better,
            worse=worse,
            correctBefore=good,
            lost100=broken,
            lost200=severe,
            lost500=cat,
            rescued=rescued,
            risk=broken / moved if moved else None,
            medianP90P95=np.percentile(errors[j], [50, 90, 95]),
        )
    return report, loss


def safe(m):
    return all(
        m[s]["lost100"] <= np.floor(t * m[s]["correctBefore"])
        and m[s]["lost200"] == 0
        and m[s]["lost500"] == 0
        for s, t in [("start", 0.0025), ("end", 0.005)]
    )


def curve(keys, pairs, method):
    out = []
    for c in cuts:
        results = {k: apply(k, pairs[k], method, [c, c]) for k in keys}
        report, _ = audit(keys, results, method)
        out.append(dict(cut=c, **report))
    return out


def select(keys, pairs, label):
    # Fit ends first, then test incremental starts against those fixed ends.
    chosen = [2.0, 2.0]
    trace = []
    for j in (1, 0):
        options = []
        for cut in cuts:
            trial = chosen.copy()
            trial[j] = cut
            out = {k: apply(k, pairs[k], "joint", trial) for k in keys}
            a, _ = audit(keys, out, "joint")
            trace.append(dict(cuts=trial, allowed=safe(a), **a))
            if safe(a):
                options.append(
                    (
                        a["deltaFix"],
                        sum(a[s]["lost100"] for s in ("start", "end")),
                        sum(a[s]["moved"] for s in ("start", "end")),
                        -cut,
                    )
                )
        chosen[j] = -min(options)[-1]
    save("selection-" + label, trace)
    return chosen


def quality(keys, pairs):
    stats = {}
    for k in keys:
        ann = track(k)
        raw = source(k)
        for rec in pairs[k]:
            i = rec["index"]
            l, r = raw[2 * i + 1 : 2 * i + 3]
            if l["reference"] is None or r["reference"] is None:
                continue
            gap = r["reference"] - l["reference"]
            truth = abs(gap) <= 0.035
            contact = rec["contact"] >= 0.72
            back = any(
                x["source"] in ("both", "backing")
                and x["songStart"] <= r["reference"] + 0.03
                and x["songEnd"] >= l["reference"] - 0.03
                for x in ann["events"]
            )
            for group in [
                "all",
                rec["lane"],
                "backing annotation" if back else "no backing annotation",
                *rec["flags"],
            ]:
                q = stats.setdefault(
                    group,
                    dict(
                        n=0, contact=0, called=0, hit=0, brier=0.0, gap150=0, copyHit=0, nativeHit=0
                    ),
                )
                q["n"] += 1
                q["contact"] += truth
                q["called"] += contact
                q["hit"] += truth and contact
                q["brier"] += (float(rec["contact"]) - truth) ** 2
                q["gap150"] += abs(gap) <= 0.15
                q["copyHit"] += abs(r["prior"] - l["reference"]) <= 0.1
                q["nativeHit"] += abs(l["prior"] - l["reference"]) <= 0.1
    for v in stats.values():
        v["brier"] /= v["n"]
    return stats


def run(stage):
    start = time.monotonic()
    keys = DEV if stage == "dev" else EVAL
    if stage != "dev":
        from freeze import check

        check()
    data = {k: pair_inputs(k) for k in DEV + ([] if stage == "dev" else EVAL)}
    variants = {"full": (0, 1, 2, 3), "geometry": (0, 1), "noCharacters": (0, 1, 2)}
    banks = {
        name: {k: decide(k, data, [h for h in DEV if h != k], g) for k in keys}
        for name, g in variants.items()
    }
    if stage == "dev":
        choices = {name: select(keys, bank, name) for name, bank in banks.items()}

        def rank(name):
            out = {k: apply(k, banks[name][k], "joint", choices[name]) for k in keys}
            a, _ = audit(keys, out, name)
            return (
                a["deltaFix"],
                sum(a[s]["lost100"] for s in ("start", "end")),
                sum(a[s]["moved"] for s in ("start", "end")),
            )

        selected = min(choices, key=rank)
        save("chosen", dict(variant=selected, cuts=choices))
    else:
        freeze = load("frozen.json")
        selected, choices = freeze["variant"], freeze["cuts"]
    pairs = banks[selected]
    chosen = choices[selected]
    save(stage + "-pairs", pairs)
    print("choice", selected, choices, flush=True)
    sweeps = {name: curve(keys, bank, "joint") for name, bank in banks.items()}
    sweeps["contact"] = curve(keys, banks["full"], "contact")
    save(stage + "-curves", sweeps)
    baselines = load(Z / "benchmark.json")
    table = {}
    damage = []
    outputs = {}
    W = native()
    truth = {k: e4.reference(track(k)) for k in keys}
    for name in [
        "native",
        "adaptive",
        "regression",
        "contact",
        "joint",
        "selected",
        "full",
        "geometry",
        "noCharacters",
        "oracle",
    ]:
        pred = banks.get(name, pairs if name == "selected" else banks["full"])
        method = "joint" if name in banks or name == "selected" else name
        out = {
            k: apply(
                k, pred[k], method, chosen if name == "selected" else choices.get(name, (-10, -10))
            )
            for k in keys
        }
        metrics, loss = audit(keys, out, name, True)
        scored = compare_words([(W[k], out[k], truth[k]) for k in keys])
        if name == "native":
            assert scored["fix100"] == baselines["E11Words"][stage]["native"]["fix100"]
        if name in ("adaptive", "regression"):
            old = baselines["words"][stage][name]
            for field in ("moves", "broken100", "fix100", "fix200"):
                assert scored[field] == old[field], (name, field, scored[field], old[field])
        table[name] = dict(scores=scored, paired=metrics, budget=safe(metrics))
        damage.extend(loss)
        print(
            name,
            scored["fix100"],
            scored["fix200"],
            scored["moves"],
            scored["broken100"],
            [(metrics[s]["lost200"], metrics[s]["lost500"]) for s in ("start", "end")],
            flush=True,
        )
        if name == "selected":
            outputs = {
                k: [
                    dict(
                        index=i,
                        startSample=round(w["start"] * source(k)[2 * i]["rate"]),
                        endSample=round(w["end"] * source(k)[2 * i]["rate"]),
                        rate=source(k)[2 * i]["rate"],
                    )
                    for i, w in enumerate(out[k])
                ]
                for k in keys
            }
    save(stage + "-damage", damage)
    save(stage + "-selected", outputs)
    save(
        stage,
        dict(
            methods=table,
            cuts=chosen,
            variant=selected,
            relation=quality(keys, pairs),
            fullRelation=quality(keys, banks["full"]),
            seconds=time.monotonic() - start,
            rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
        ),
    )


if __name__ == "__main__":
    run(sys.argv[1])
