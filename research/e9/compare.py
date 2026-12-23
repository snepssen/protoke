"""Paired view benchmark. Every condition sees exactly the same cut list."""

import gzip, json, time, resource
import numpy as np
from features import OUT, CFG, dump, peaks
from samples import clips
from model import Predictor
from scoring import metrics
from views import observations, map_samples


def variants():
    yield "original", 1, "dry", "before"
    for m in ["resample", "rubberband", "wsola", "phase", "paul", "short", "features"]:
        for f in CFG["factors"]:
            yield m, f, "dry", "before"
    for fx in ["filter", "noise", "delay", "dereverb", "harmonic", "residual", "leak"]:
        yield "original", 1, fx, "before"
        for order in ["before", "after"]:
            yield "short", 2, fx, order


def subset():
    for c in clips("test"):
        if (
            c.group in ("sing", "read")
            and int(c.name.split(":")[1]) >= CFG["transformSecondsPerTake"]
        ):
            continue
        if c.group == "digital" and not c.name.startswith(("clocked-", "polish-", "fricatives-")):
            continue
        yield c


def main():
    predictor = Predictor(OUT / "direct.pt")
    det = json.loads((OUT / "training.json").read_text())["thresholds"][0]
    cases = list(subset())
    report = {}
    with gzip.open(OUT / "maps.jsonl.gz", "wt") as log:
        for method, f, fx, order in variants():
            key = f"{method}-{f}-{fx}-{order}"
            started = time.monotonic()
            groups = {"direct": {}, "det": {}}
            support = []
            for c in cases:
                if fx == "leak" and c.bed is None:
                    continue
                t, x, s, mapped, meta = observations(c, method, f, fx, order)
                if not np.all(np.isfinite(x)) or not np.all(np.isfinite(s)):
                    raise ValueError(f"nonfinite measurements for {c.name} {key}")
                if "medianSupportMs" in meta:
                    support.append(meta["medianSupportMs"])
                entry = dict(
                    name=c.name, condition=key, rate=c.sr, clipLength=len(c.x), mapping=meta
                )
                if method == "features":
                    hop = meta["sourceHop"]
                    lo = np.floor(np.arange(len(t)) / f).astype(int) * hop
                    hi = np.minimum(len(c.x), lo + hop + 1)
                else:
                    _, lo, hi = map_samples(meta, t, len(c.x), meta["outputSamples"])
                if fx != "dry":
                    lo[:] = 0
                    hi[:] = len(c.x)
                for name, v, h in [("det", s, det), ("direct", predictor(x)[:, :2], predictor.h)]:
                    ids = peaks(v, h, t[1] / c.sr)
                    accepted = [
                        i[(mapped[i] > 0.025 * c.sr) & (mapped[i] < len(c.x) - 0.025 * c.sr)]
                        for i in ids
                    ]
                    pos = [mapped[i] for i in accepted]
                    entry[name] = [
                        np.column_stack([t[i], mapped[i], lo[i], hi[i]]).tolist() for i in accepted
                    ]
                    groups[name].setdefault(c.group, []).append((c, pos))
                    if c.group == "digital" and c.name.endswith("-leak"):
                        groups[name].setdefault("leakSubset", []).append((c, pos))
                print(json.dumps(entry), file=log)
            row = {k: {g: metrics(r) for g, r in group.items()} for k, group in groups.items()}
            row.update(
                seconds=time.monotonic() - started,
                rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                supportMs=float(np.median(support)) if support else None,
            )
            print(key, round(row["seconds"], 2), flush=True)
            report[key] = row
            dump("views.json", report)


if __name__ == "__main__":
    main()
