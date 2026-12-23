"""Preserve original occurrence pairings when auditing damage, including close calls."""

from collections import Counter
import numpy as np
from evidence import load, dump, track, native, DEV, EVAL
from ownership import apply, KEYS, observe
import e4_reconcile as e4
import e5_score as e5

TOL = (10, 20, 30, 50, 100, 200, 500)


def audit(rows):
    a, b = [np.array([abs(r[key] - r["reference"]) for r in rows]) for key in ("prior", "estimate")]
    return dict(
        n=len(a),
        moved=int(np.sum(a != b)),
        old=np.percentile(a * 1000, [50, 90, 95]) if len(a) else None,
        new=np.percentile(b * 1000, [50, 90, 95]) if len(a) else None,
        counts={
            ms: dict(
                prior=int(sum(a <= ms / 1000)),
                proposed=int(sum(b <= ms / 1000)),
                broken=int(sum((a <= ms / 1000) & (b > ms / 1000))),
                recovered=int(sum((b <= ms / 1000) & (a > ms / 1000))),
            )
            for ms in TOL
        },
    )


def run():
    W = native()
    damage = []
    stats = {}
    records = []
    for part, keys in [("dev", DEV), ("evaluation", EVAL)]:
        tables = {m: [] for m in ["adaptive", "regression"]}
        for k in keys:
            ann = track(k)
            ref = e4.reference(ann)
            match = e5.score(W[k], ref)
            pairs = {
                i: ref[j]
                for i, j in match["pairs"]
                if match["classes"][j] in ("exact", "normalised")
            }
            rows = load(k + "-decisions")
            predictions = [
                [r[a] for a in ("identity", "trust100", "trust30", "inferredShift")] for r in rows
            ]
            _, other = apply(
                observe(k, W[k]), predictions, load("frozen")["limits"], W[k], "regression"
            )
            for r, h in zip(rows, other):
                i = r["index"]
                g = pairs.get(i)
                side = r["side"]
                # Region policy is advisory. No group in this corpus has qualified for highlight.
                state = {"local": "corrected", "reconstructed": "corrected"}.get(
                    r["decision"], r["decision"]
                )
                records.append(
                    dict(
                        song=k,
                        index=i,
                        side=KEYS[side],
                        rate=r["rate"],
                        prior=round(r["prior"] * r["rate"]),
                        estimate=r["sample"],
                        state=state,
                        inferred=round((r["prior"] + r["inferredShift"]) * r["rate"]),
                        identity=r["identity"],
                        trust100=r["trust100"],
                        physical=r["physical"],
                        energyFall=None
                        if r["energyFall"] is None
                        else round(r["energyFall"] * r["rate"]),
                        echoEnd=None,
                        display="word" if r["identity"] >= 0.67 else "unresolved",
                        accepted=False,
                    )
                )
                if not g:
                    continue
                assert r["reference"] == g[KEYS[side]]
                overlap = any(
                    e["source"] in ("backing", "both")
                    and min(e["songEnd"], g["end"]) - max(e["songStart"], g["start"]) >= 0.03
                    for e in ann["events"]
                )
                edited = any(
                    e.get("edited")
                    and e["songStart"] == g["start"]
                    and e["songEnd"] == g["end"]
                    and e["text"] == g["text"]
                    for e in ann["events"]
                )
                for mode, row in [("adaptive", r), ("regression", h)]:
                    item = dict(
                        **{
                            key: row[key]
                            for key in (
                                "song",
                                "index",
                                "side",
                                "word",
                                "prior",
                                "estimate",
                                "decision",
                                "phone",
                                "trust100",
                            )
                        },
                        reference=r["reference"],
                        backing=overlap,
                        edited=edited,
                        prefilled=g["prefilled"],
                    )
                    tables[mode].append(item)
                    broken = [
                        ms
                        for ms in TOL
                        if abs(item["prior"] - r["reference"])
                        <= ms / 1000
                        < abs(item["estimate"] - r["reference"])
                    ]
                    if broken:
                        damage.append(dict(method=mode, split=part, brokenMs=broken, **item))
        stats[part] = {}
        for mode, table in tables.items():
            strata = {
                "all": lambda r: True,
                "edited": lambda r: r["edited"],
                "unseeded": lambda r: not r["prefilled"],
                "backing": lambda r: r["backing"],
                "other": lambda r: not r["backing"],
                "protected": lambda r: r["decision"] == "protected",
            }
            for phone in {r["phone"] for r in table}:
                strata["hint-" + str(phone)] = lambda r, p=phone: r["phone"] == p
            stats[part][mode] = {
                s: [audit([r for r in table if pred(r) and r["side"] == j]) for j in (0, 1)]
                for s, pred in sorted(strata.items())
            }
            for s in ("all", "backing", "edited", "unseeded"):
                print(
                    part,
                    mode,
                    s,
                    [
                        (
                            r["n"],
                            r["counts"][100]["broken"],
                            r["counts"][100]["recovered"],
                            r["counts"][200]["broken"],
                            r["counts"][500]["broken"],
                        )
                        for r in stats[part][mode][s]
                    ],
                )
    dump("damage", damage)
    dump("strata", stats)
    dump(
        "boundary-review",
        dict(
            schema="protoke.boundary-review/1",
            clock="master samples",
            counts=dict(Counter(r["state"] for r in records)),
            boundaries=records,
        ),
    )


if __name__ == "__main__":
    run()
