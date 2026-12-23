"""Measure seam risk against the standard path and the E3 song reference separately."""

import re
import numpy as np
from evidence import T, U, dump, load, track
from pairs import load as read
from scoring import match
import e4_reconcile as e4
import e5_score as e5
from songs11 import compare_words


def measure():
    def timer(key):
        text = (T / key / "cost").read_text()
        return dict(
            rss=int(re.search(r"(\d+)\s+maximum resident", text)[1]),
            wall=float(re.search(r"([.\d]+) real", text)[1]),
        )

    def data(key):
        return np.fromfile(next((T / key).glob("*.f16")), dtype="<f2").reshape(-1, 921).astype("f")

    a, b = data("standard"), data("low")
    assert a.shape == b.shape and np.isfinite(a).all() and np.isfinite(b).all()
    d = np.abs(np.exp(a) - np.exp(b)).sum(axis=1) / 2
    frames = np.arange(len(a)) * 0.02

    def seam(ts, step):
        return np.min(abs(ts[:, None] - np.arange(step, frames[-1], step)), axis=1) <= 0.5

    def detail(mask):
        nonblank = mask & ((a.argmax(1) != 0) | (b.argmax(1) != 0))
        return dict(
            n=int(mask.sum()),
            argmax=float((a[mask].argmax(1) == b[mask].argmax(1)).mean()),
            nonblankUnion=int(nonblank.sum()),
            nonblankAgreement=float((a[nonblank].argmax(1) == b[nonblank].argmax(1)).mean()),
            meanTV=d[mask].mean(),
            p95TV=np.percentile(d[mask], 95),
        )

    out = {}
    ref = e4.reference(track("01"))

    def clip(doc):
        return [w for w in doc["words"] if 135 <= w["start"] < 210]

    standard = load("standard/out")
    for key, step in [("standard", 26), ("low", 8)]:
        obj = load(key + "/out")
        w = clip(obj)
        q = e5.score(w, ref)
        evidence = np.array([v["start"] for v in obj["events"]])
        ends = np.array([v["end"] for v in obj["events"]])
        result = dict(
            **timer(key),
            cost=obj["cost"],
            frames=len(a),
            frameStep=0.02,
            bytes=a.size * 2,
            words=len(obj["words"]),
            events=len(evidence),
            crop=step,
            wordScore={
                k: v
                for k, v in compare_words([(w, w, ref)]).items()
                if k not in ("moves", "broken100")
            },
            identity={
                k: q[k]
                for k in ("exact", "normalised", "missing", "displaced", "duplicate", "insertion")
            },
        )
        edges = {}
        for name, est in [("start", evidence), ("end", ends)]:
            old = np.array([v[name] for v in standard["events"]])
            i, j = match(est, old, 0.05)
            edges[name] = dict(
                matched50=len(i),
                extra=len(est) - len(i),
                missing=len(old) - len(j),
                absoluteMs=np.percentile(abs(est[i] - old[j]) * 1000, [50, 90, 95]),
                seamExtra=seam(np.delete(est, i), step).sum(),
                seamMissing=seam(np.delete(old, j), step).sum(),
                seamN=seam(old, step).sum(),
                seamTimesExtra=np.delete(est, i)[seam(np.delete(est, i), step)],
                seamTimesMissing=np.delete(old, j)[seam(np.delete(old, j), step)],
            )
        result["eventsVsStandard"] = edges
        out[key] = result
    cold = read(U / "cold.json")
    out["replay"] = {
        k: cold[k] == standard[k]
        for k in ["words", "events", "channels", "repetitions", "sampleRate"]
    }
    out["posteriors"] = dict(
        all=detail(frames >= 0),
        lowSeams=detail(seam(frames, 8)),
        standardSeams=detail(seam(frames, 26)),
        away=detail(~seam(frames, 8) & ~seam(frames, 26)),
    )
    dump("memory", out)


if __name__ == "__main__":
    measure()
