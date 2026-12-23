"""Original-speed candidates on the E9 grid. No retraining or writing prior artefacts."""

from collections import defaultdict
import json, time, resource
import numpy as np
from scipy.ndimage import maximum_filter1d, minimum_filter1d
from features import adjacent
from continuity import Model, direct, inputs, measure, det, detailed
from alignment import protect
from scoring import detect, match, ratio
from studio import U

TOLS = (10, 20, 30, 50, 100)


def dump(key, value):
    (U / (key + ".json")).write_text(
        json.dumps(value, default=lambda v: v.tolist(), allow_nan=False, indent=1)
    )


def distribution(e, total, proposed):
    e = abs(np.array(e))
    return dict(
        reference=total,
        proposals=proposed,
        matched=len(e),
        medianP90P95=np.percentile(e, [50, 90, 95]) if len(e) else None,
        coverage=ratio(len(e), total),
        within={
            ms: dict(
                hits=int((e <= ms).sum()),
                precision=ratio((e <= ms).sum(), proposed),
                recall=ratio((e <= ms).sum(), total),
            )
            for ms in TOLS
        },
    )


def adaptive(x, p, z):
    # Compare both sides of the putative junction, ignoring uniform gain.
    envelope = x[:, 40:60] - x[:, 30:31]
    shape = np.std(adjacent(envelope, 10) - adjacent(envelope, -10), axis=1)
    dip = maximum_filter1d(x[:, 0], 17) - minimum_filter1d(x[:, 0], 17)
    contrast = abs(adjacent(p[:, 4], 10) - adjacent(p[:, 4], -10))
    relief = np.maximum.reduce(
        [(shape - 3) / 6, (dip - 6) / 13, contrast, (0.6 - z[:, 5]) * 1.9]
    ).clip(0, 1)
    return z[:, :2] * (1 - relief[:, None]) + p[:, :2] * 1.1 * relief[:, None]


def detail(rows):
    out = detailed(rows)
    for k, key in enumerate(("attack", "release")):
        err = []
        count = total = 0
        for c, p in rows:
            ref = c.edges()[k]
            i, j = match(p[k], ref, 0.1 * c.sr)
            err.extend((p[k][i] - ref[j]) * 1000 / c.sr)
            count += len(p[k])
            total += len(ref)
        out[key] = distribution(err, total, count)
        out[key]["independentMatches"] = {}
        for ms in TOLS:
            hits = sum(len(match(p[k], c.edges()[k], ms * c.sr / 1000)[0]) for c, p in rows)
            out[key]["independentMatches"][ms] = dict(
                hits=hits,
                p=ratio(hits, count),
                r=ratio(hits, total),
                f1=ratio(2 * hits, count + total),
            )
    return out


def main():
    start = time.monotonic()
    model = Model()
    groups = defaultdict(lambda: defaultdict(list))
    for split in ("test", "hold"):
        for c in inputs(split):
            t, x, s = measure(c.x, c.sr)
            p = direct(x)
            z = model(x, p)
            for name, (y, h) in dict(
                deterministic=(s, det),
                direct=(p[:, :2], direct.h),
                guard=(protect(t, x, p, s, det, c.sr), direct.h),
                continuity=(z[:, :2], 0.55),
                fixed=(0.5 * (z[:, :2] + 1.1 * p[:, :2]), 0.55),
                adaptive=(adaptive(x, p, z), 0.55),
            ).items():
                pair = detect(c, t, y, h)
                for key in {
                    split + "/" + c.group,
                    c.name[:4]
                    if c.group == "sing"
                    else c.group + "-" + c.name.split("-")[-1]
                    if c.group in ("digital", "sustain")
                    else split + "/" + c.group,
                }:
                    groups[key][name].append((c, pair))
    output = {
        g: {name: detail(rows) for name, rows in methods.items()} for g, methods in groups.items()
    }
    dump("edges", output)
    dump(
        "cpu",
        dict(wall=time.monotonic() - start, rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss),
    )
    for g in ("test/sing", "hold/sing", "test/digital"):
        for key, row in output[g].items():
            s = row.get("30", row.get("10"))
            print(
                g,
                key,
                *[round(s[k]["f1"], 3) for k in ("on", "off")],
                s["splits"],
                s["merged"],
                s["on"]["repeatRecall"],
            )


if __name__ == "__main__":
    main()
