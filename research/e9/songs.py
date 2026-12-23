"""E8 scorer replay and non-destructive proposals. Analysis consumes cached audio, never lyrics for peaks."""

import json, time, resource
import numpy as np
import e4_reconcile as e4
import e5_score as e5
import e7_repeats as e7
from alignment import refine, align
from features import CFG, OUT, ROOT, dump, measure
from model import Predictor
from samples import read


def track(k):
    return json.loads(
        next((ROOT / "corpora/annotation-e3").glob(k + "*/*annotations.json")).read_text()
    )


def native():
    return json.loads((ROOT / "runs/e8/native/native_word_timeline.json").read_text())


def infer(file, start, seconds, predictor):
    import soundfile as sf

    sr = sf.info(file).samplerate
    result = []
    for a in range(0, seconds, CFG["chunkSeconds"]):
        b = min(seconds, a + CFG["chunkSeconds"])
        pad = min(0.25, start + a)
        n = round((start + a - pad) * sr)
        x, _ = read(file, n, round(sr * (b - a + pad + 0.25)))
        t, X, _ = measure(x, sr)
        keep = (t + n >= round((start + a) * sr)) & (t + n < round((start + b) * sr))
        result.append((t[keep] + n, X[keep], predictor(X)[keep]))
    return (*map(np.concatenate, zip(*result)), sr)


def repeated(t, p, sr, h, hidden=None):
    """Reuse E5b hidden vectors only within neighbouring onset candidates."""
    from features import peaks

    ix = peaks(p[:, :1], h, (t[1] - t[0]) / sr, 0.034)[0]
    if hidden:
        with np.load(hidden) as z:
            meta = json.loads(str(z["meta"]))
            H = e7.unit(z["hidden"].astype("f"))
        times = meta["frame0_master_s"] + 0.01 + np.arange(len(H)) * meta["frame_hop_s"]
    runs = []
    for u, v, w in zip(ix, ix[1:], ix[2:]):
        a, b, c = t[[u, v, w]] / sr
        if not 0.035 < b - a < 0.42 or not 0.55 < (c - b) / (b - a) < 1.8:
            continue
        if hidden:

            def fragment(x, y):
                return H[
                    np.clip(
                        np.searchsorted(times, np.linspace(x, y, 5, endpoint=False)), 0, len(H) - 1
                    )
                ]

            if (fragment(a, b) * fragment(b, c)).sum(1).mean() < 0.80:
                continue
        elif p[max(v - 3, 0) : v + 4, 3].max() < 0.45:
            continue
        if runs and runs[-1]["end"] == b:
            r = runs[-1]
            r["fragments"].append([b, c])
            r.update(end=c, count=r["count"] + 1)
        else:
            runs.append(dict(start=a, end=c, count=2, fragments=[[a, b], [b, c]]))
    return runs


def main():
    before = time.monotonic()
    direct = Predictor(OUT / "direct.pt")
    base = native()
    research = json.loads((ROOT / "runs/e8/arbitration/E8_word_timeline.json").read_text())
    rows = {}
    repeats = {}
    extra = {}
    proposed = {}
    for k, W in base.items():
        ann = track(k)
        start = ann["start"]
        duration = ann["duration"]
        ref = e4.reference(ann)
        rows[k] = {}
        proposed[k] = {}
        repeats[k] = {}
        for label, w in [("native", W), ("E8", research[k])]:
            rows[k][label] = e5.score(w, ref)
        for label in ["lead", "separated"]:
            if label == "lead":
                path = ann["sources"]["lead"]["path"]
                origin = start
            else:
                path = next((ROOT / "derived/e4").glob(k + "*/separated/*.wav"))
                origin = 5
            t, x, p, sr = infer(path, origin, duration, direct)
            t += round((start - origin) * sr)
            updated = [refine(w, t / sr, p, direct.h) for w in W]
            rows[k][label] = e5.score(updated, ref)
            proposed[k][label] = [
                dict(original=w, proposal=v) for w, v in zip(W, updated) if w != v
            ]
            if label == "lead":
                examples = [align(w, t, x, p, sr, direct.h) for w in W]
                dump(k + "-timeline.json", dict(rate=sr, annotations=examples))
                extra[k] = dict(
                    words=len(W),
                    candidates=sum(a["level"] == "group candidate" for a in examples),
                    automatic=0,
                )
                for mode in ["head", "hidden"]:
                    runs = repeated(
                        t,
                        p,
                        sr,
                        direct.h,
                        ROOT / f"runs/e5b/grapheme/{k}-lead-music-fp32-hidden.npz"
                        if mode == "hidden"
                        else None,
                    )
                    repeats[k][mode] = e7.score(runs, *e7.real_reference(ann))
                    extra[k][mode] = runs
        print(k, [s["word_fix_100"] for s in rows[k].values()], flush=True)
    results = {}
    for name, ids in [("development", e4.DEV), ("exploratory", e4.HELD)] + [(k, [k]) for k in rows]:
        results[name] = {s: e5.summarise([rows[k][s] for k in ids]) for s in rows["01"]}
        results[name]["repetition"] = {
            mode: e7.summarise([repeats[k][mode] for k in ids]) for mode in ("head", "hidden")
        }
    dump("anchors.json", proposed)
    dump("runs.json", extra)
    results["resources"] = dict(
        seconds=time.monotonic() - before, rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    )
    dump("songs.json", results)


if __name__ == "__main__":
    main()
