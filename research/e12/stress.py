"""Known source cuts and negative controls. Never label an estimated phone as measured."""

import json, subprocess
import numpy as np
from scipy import signal
import soundfile as sf
from evidence import T, U, R, dump, read, Model, direct, adaptive
from repeats12 import correlate, classify
from features import measure, peaks
from scoring import match
from passages import LAB

SR = 48000


def n(t):
    return round(t * SR)


def tones(v):
    c = v["channels"]
    f = np.array(c["f0"])
    mask = (
        (f > 720)
        & (np.abs(f - c["centroid"]) < 0.08 * f)
        & (np.array(c["voicing"]) > 0.9)
        & (np.array(c["flatness"]) < -50)
    )
    return [
        [c["origin"] + i * c["hop"], c["origin"] + j * c["hop"]]
        for i, j in np.flatnonzero(np.diff(np.r_[False, mask, False])).reshape(-1, 2)
        if (j - i) * c["hop"] >= 0.12
    ]


def run():
    rng = np.random.default_rng(912)
    m = Model()
    out = {}

    def test(name, y, events):
        t, x, _ = measure(y.astype("f"), SR)
        p = direct(x)
        z = m(x, p)
        row = dict(expected=events)
        for label, scores, cut in [
            ("E9", p[:, :2], direct.h),
            ("E10", z[:, :2], 0.55),
            ("adaptive", adaptive(x, p, z), 0.55),
        ]:
            measures = []
            for j, ids in enumerate(peaks(scores, cut, t[1] / SR)):
                truth = np.array([e[j] for e in events])
                times = t[ids]
                ix, iy = match(times, truth, n(0.03))
                measures.append(
                    dict(
                        samples=times,
                        hits30=len(ix),
                        miss30=len(truth) - len(ix),
                        extra30=len(times) - len(ix),
                        signedSamples=times[ix] - truth[iy],
                    )
                )
            row[label] = measures
        out[name] = row
        print(name, [r["samples"] for r in row["adaptive"]])

    t = np.arange(SR) / SR

    def vowel(f):
        phase = np.cumsum(f) * 2 * np.pi / SR
        return 0.14 * np.sin(phase) + 0.065 * np.sin(2 * phase) + 0.03 * np.sin(5 * phase)

    wave = vowel(220 + t * 0)
    for ms in (0, 2, 5, 10, 20, 40):
        b = n(0.45 + ms / 1000)
        y = wave.copy()
        y[: n(0.1)] = 0
        y[n(0.45) : b] = 0
        y[n(0.8) :] = 0
        test("gap" + str(ms), y, [(n(0.1), n(0.45)), (b, n(0.8))])
    dry = wave * ((t >= 0.1) & (t < 0.55))
    noise = (
        signal.sosfilt(signal.butter(4, 5000, "highpass", fs=SR, output="sos"), rng.normal(size=SR))
        * 0.038
    )
    test(
        "overlap", dry + noise * ((t >= 0.51) & (t < 0.71)), [(n(0.1), n(0.55)), (n(0.51), n(0.71))]
    )
    test("fade", dry * np.clip((0.55 - t) / 0.22, 0, 1), [(n(0.1), n(0.55))])
    test(
        "glide",
        vowel(150 + 250 * t + 10 * np.sin(40 * t)) * ((t >= 0.1) & (t < 0.88)),
        [(n(0.1), n(0.88))],
    )
    test("lateCopy", dry + 0.35 * np.roll(dry, n(0.24)), [(n(0.1), n(0.55))])
    # Identical samples are compatible with two intentions.
    spoken, sr = read(U / "spoken.master.wav")
    u = signal.resample_poly(spoken, SR, sr)[n(0.09) : n(0.29)]
    y = np.zeros(SR)
    pairs = {}
    for label, v in [
        ("dry", u),
        ("echo", u * 0.35),
        ("quieterRetrigger", u * 0.35),
        ("modulated", signal.resample(u, n(0.18))),
    ]:
        y[:] = 0
        y[n(0.1) : n(0.1) + len(u)] = u
        y[n(0.44) : n(0.44) + len(v)] = v
        events = [(n(0.1), n(0.1) + len(u))]
        if label != "echo":
            events.append((n(0.44), n(0.44) + len(v)))
        test(label, y, events)
        corr = correlate(u, v)
        pairs[label] = dict(
            wave=corr,
            decisionAtKnownCuts=classify(1.0, corr, 20 * np.log10(np.std(v) / np.std(u)), 0.0, 0.0),
        )
    # Cross-check the narrowband heuristic on existing v2 evidence and an instrumental decoy.
    path = T / "tone.wav"
    sf.write(
        path, 0.007 * np.sin(2 * np.pi * 940 * t) * ((t >= 0.1) & (t < 0.88)), SR, subtype="PCM_24"
    )
    subprocess.run(
        [
            T / "Protoke.app/Contents/MacOS/protokealign",
            "perform",
            "--audio",
            path,
            "--stem",
            path,
            "--transcript",
            U / "lab.words.json",
            "--model-dir",
            R / "cache/models/music-lyrics/5a75dac46091289a9040ac88fca5cf288ea85699",
            "--cache",
            T / "tone-cache",
            "--output",
            T / "tone.json",
        ],
        check=True,
    )
    diagnostics = {}
    for v in [*sorted(U.glob("*.v2.json")), T / "tone.json"]:
        data = json.loads(v.read_text())
        diagnostics[v.stem] = dict(
            tones=tones(data), events=len(data["events"]), repeatReports=len(data["repetitions"])
        )
        if v.name == "lab.v2.json":
            diagnostics[v.stem]["intervals"] = [
                dict(
                    name=tag,
                    bounds=[n(a), n(b)],
                    events=sum(e["start"] < b and e["end"] > a for e in data["events"]),
                )
                for a, b, tag in LAB
            ]
    print(diagnostics["lab.v2"], diagnostics["tone"])
    dump(
        "stress",
        dict(
            rate=SR,
            fixtures=out,
            knownPairIdentityAssumed=pairs,
            controlTone=[n(0.1), n(0.88)],
            sharedDiagnostics=diagnostics,
        ),
    )


if __name__ == "__main__":
    run()
