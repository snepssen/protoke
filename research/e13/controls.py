"""Descriptive follow-up. No fitting decisions after the freeze."""

import numpy as np
from joint import load, save, Z, R
from evidence import U
from freeze import check
from initials import inputs, refs, train, measure, direct, find, score
from samples import read
from features import peaks


def hard():
    clf = train()
    rows = []
    for c in inputs("hold"):
        if c.group != "sing":
            continue
        for word, seq in refs(c):
            if len(seq) < 2:
                continue
            a, b = seq[0][:2]
            y = c.x.copy()
            y[round(a * c.sr) : round(b * c.sr)] = 0
            lo = max(0, round((b - 0.56) * c.sr))
            hi = min(len(y), round((b + 0.55) * c.sr))
            t, x, _ = measure(y[lo:hi], c.sr)
            result = find(
                (t + lo) / c.sr,
                x,
                direct(x),
                clf.predict_proba(x),
                clf.classes_,
                [v[2] for v in seq],
                b,
                seq[-1][1],
                "class",
            )
            rows.append(
                dict(
                    clip=c.name,
                    word=word,
                    rate=c.sr,
                    trial="hard",
                    expected=None,
                    trueSuffix=seq[1][0],
                    **result,
                )
            )
    return dict(
        cases=rows,
        metrics=score(rows, load("frozen.json")["initial"]["class"]),
        prior=load(Z / "initial.json")["hold/deleted/trust"],
    )


def cues(v, a, b):
    ev = [e for e in v["events"] if e["start"] < b and e["end"] > a]
    ch = v["channels"]
    f0 = np.array(ch["f0"])
    t = np.arange(len(f0)) * ch["hop"] + ch["origin"]
    pitch = f0[(t >= a) & (t < b) & (f0 > 0)]
    return dict(
        seconds=[a, b],
        active=len(ev),
        unlinked=sum(not e["linkedWords"] for e in ev),
        attacks=sum(a <= q < b for e in ev for q in e["articulationOnsets"]),
        repetitions=sum(e["start"] < b and e["end"] > a for e in v["repetitions"]),
        pitchP10P90=np.percentile(pitch, [10, 90]) if len(pitch) else None,
    )


def main():
    check()
    cases = {}
    for file in sorted(U.glob("*.v2.json")):
        v = load(file)
        cases[file.name.split(".v2")[0]] = cues(v, 0, v["duration"])
    v = load(U / "cold.json")
    for k, (a, b) in dict(
        fireworks=(121.6, 124.25), pseudo=(178, 189), retriggers=(195, 205)
    ).items():
        cases[k] = cues(v, a, b)
    # Voice Forge schedule is a source-side control, never a human reference.
    voice = {}
    for name in ("fricatives", "reduced", "polish", "spanish", "invented", "scat"):
        path = R / f"derived/e6-fixtures/takes/{name}.wav"
        if not path.exists():
            path = R / f"runs/e9/takes/{name}.wav"
        y, sr = read(path)
        t, x, _ = measure(y, sr)
        p = direct(x)
        ids = peaks(p[:, :2], direct.h, t[1] / sr)
        voice[name] = dict(
            rate=sr,
            samples=len(y),
            attacks=len(ids[0]),
            releases=len(ids[1]),
            fricationFraction=np.mean(p[:, 4] > 0.5),
            scheduledWords=len(load(path.with_suffix(".json"))["words"])
            if path.with_suffix(".json").exists()
            else None,
        )
    result = dict(cases=cases, voice=voice, hard=hard())
    save("controls", result)
    print(result["hard"]["metrics"])


if __name__ == "__main__":
    main()
