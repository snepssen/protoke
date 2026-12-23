"""Refine only the existing fragments. Keep cause unresolved without independent evidence."""

import numpy as np
from scipy.signal import find_peaks
from joint import load, save, DEV, EVAL, R, Z, track, features
import e7_repeats as e7


def refine(r, f, bpm):
    ts = f["t"] / f["sr"]
    a = f["a"]
    z = f["z"]
    supp = r["support"]
    period = r["fragments"][1][0] - r["start"]
    onGrid = bool(bpm and abs(period * bpm / 60 * 4 - round(period * bpm / 60 * 4)) < 0.14)
    flags = []
    if supp["wave"] > 0.85 and supp["levelChange"] < -4:
        flags.append("echo or attenuated retrigger")
    if supp["bleed"] > 3:
        flags.append("other source possible")
    if supp["continuity"] > 0.65 and r["kind"] == "unknown repeated fragment":
        flags.append("sustained possible")

    def edge(t, j):
        ids = np.flatnonzero(abs(ts - t) < 0.09)
        if len(ids) < 3 or flags:
            return t
        ids = ids[find_peaks(a[ids, j], height=0.46)[0]]
        if not len(ids):
            return t
        mates = np.searchsorted(ts, np.column_stack([ts[ids] - period, ts[ids] + period])).clip(
            0, len(ts) - 1
        )
        utility = (
            a[ids, j]
            - 0.32 * z[ids, 5]
            + (0.23 if onGrid else 0.14) * a[mates, j].max(1)
            - 3 * abs(ts[ids] - t)
        )
        return ts[ids[utility.argmax()]] if utility.max() > 0.42 else t

    fr = []
    for a0, b0 in r["fragments"]:
        start, end = edge(a0, 0), edge(b0, 1)
        fr.append([start, end] if end - start >= 0.025 else [a0, b0])
    if any(v[0] <= u[0] or v[1] <= u[1] for u, v in zip(fr, fr[1:])):
        fr = r["fragments"]
    return dict(
        **{**r, "fragments": fr, "start": fr[0][0], "end": fr[-1][1]},
        quarterBeatCompatible=onGrid,
        flags=flags,
        cause="unresolved",
    )


def run():
    from freeze import check

    check()
    runs = load(Z / "runs.json")
    result = {}
    reports = {}
    for k, raw in runs.items():
        path = R / f"runs/e10/{k}.structure.json"
        bpm = load(path)["tempo"]["bpm"] if path.exists() else None
        f = features(k)
        new = [refine(r, f, bpm) for r in raw]
        result[k] = new
        reports[k] = [e7.score(q, *e7.real_reference(track(k))) for q in (raw, new)]
    summary = {
        name: [e7.summarise([reports[k][j] for k in keys]) for j in (0, 1)]
        for name, keys in [("dev", DEV), ("evaluation", EVAL), ("all", DEV + EVAL)]
    }
    assert summary["all"][0] == load(Z / "repeats.json")["all"]["hierarchy"]
    save("repeat", dict(runs=result, metrics=summary))


if __name__ == "__main__":
    run()
