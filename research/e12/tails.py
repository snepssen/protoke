"""Diagnostic separation of lexical ends, energy decay and the following word."""

from collections import defaultdict
import numpy as np
from evidence import load, dump, DEV, EVAL


def main():
    report = {}
    for part, keys in [("dev", DEV), ("evaluation", EVAL)]:
        songs = [load(k + "-decisions") for k in keys]
        rows = [r for s in songs for r in s]
        ends = [r for r in rows if r["side"] and r["reference"] is not None]
        energy = [r for r in ends if r["energyFall"] is not None]
        near = [
            (r, s[j + 1])
            for s in songs
            for j, r in enumerate(s[:-1])
            if r["side"]
            and r["reference"] is not None
            and s[j + 1]["reference"] is not None
            and abs(s[j + 1]["reference"] - r["reference"]) <= 0.15
        ]

        def metric(values):
            return dict(
                n=len(values),
                medianP90P95=np.percentile(np.abs(values) * 1000, [50, 90, 95]) if values else None,
                within100=sum(abs(z) <= 0.1 for z in values),
            )

        def compare(pairs):
            return {
                key: metric([val[key] - r["reference"] for r, val in pairs])
                for key in ("prior", "estimate")
            }

        calibration = {}
        for side in [0, 1]:
            bins = defaultdict(list)
            for r in rows:
                if r["side"] == side:
                    bins[min(9, int(r["trust100"] * 10))].append(r)
            calibration[side] = {
                str(b): dict(
                    n=len(v),
                    score=np.mean([r["trust100"] for r in v]),
                    hit=np.mean(
                        [
                            r["reference"] is not None and abs(r["prior"] - r["reference"]) <= 0.1
                            for r in v
                        ]
                    ),
                )
                for b, v in sorted(bins.items())
            }
        data = dict(
            endpoints=len(ends),
            levelFall=metric([r["energyFall"] - r["reference"] for r in energy]),
            sameSubset=compare([(r, r) for r in energy]),
            adjacentWithin150=dict(
                overlap=sum(r["reference"] > q["reference"] for r, q in near),
                touch=sum(r["reference"] == q["reference"] for r, q in near),
                nextAsEnd=compare(near),
                own=compare([(r, r) for r, q in near]),
            ),
            calibration=calibration,
        )
        report[part] = data
        print(
            part,
            len(energy),
            data["levelFall"],
            data["sameSubset"]["estimate"],
            data["adjacentWithin150"],
        )
    dump("tails", report)


if __name__ == "__main__":
    main()
