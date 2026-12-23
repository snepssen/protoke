"""Exploratory excerpts. No language recogniser, no writes to the reference timeline."""

import json
import numpy as np
from scipy import signal, ndimage
import soundfile as sf
from continuity import C, D, Model, save, measure, direct
from arrangement import source
from samples import read
from features import peaks
from songs import infer

SR = 48000
CASES = dict(
    C["cases"],
    eeps=["poor", 40, 49],
    objections=["poor", 196, 205],
    fresh=["fresh", 41, 49],
    lab=["lab", 0, 14],
)
LAB = [
    (0.45, 2.4, "hum"),
    (2.84, 4.14, "whistle"),
    (4.65, 5.75, "frication"),
    (6.32, 7.86, "vowel"),
    (8.42, 9.52, "retrigger"),
    (10, 10.48, "nasal"),
    (10.72, 11, "plosive"),
    (11.25, 11.67, "affricate"),
    (12, 12.5, "whisper"),
    (12.82, 13.2, "breath"),
]


def synth():
    x = np.zeros(SR * 14, dtype="f")
    rng = np.random.default_rng(42)
    for a, b, tag in LAB:
        t = np.arange(round(SR * (b - a))) / SR
        f = (
            180 + 35 * (np.floor(t * 2) % 3)
            if tag == "hum"
            else 960 + 50 * np.sin(9 * t)
            if tag == "whistle"
            else 215 + 12 * np.sin(32 * t)
        )
        phase = np.cumsum(f) * 2 * np.pi / SR
        y = np.sin(phase)
        if tag != "whistle":
            y += 0.3 * np.sin(2 * phase)
        if tag in ("frication", "breath", "whisper", "affricate", "plosive"):
            y = (
                signal.sosfilt(
                    signal.butter(
                        4, 4200 if tag != "breath" else 600, fs=SR, btype="high", output="sos"
                    ),
                    rng.normal(size=len(t)),
                )
                * 0.38
            )
            if tag == "affricate":
                y[t < 0.06] = 0
            if tag == "plosive":
                y *= np.exp(-45 * t)
        if tag == "retrigger":
            y *= np.minimum(1, np.maximum(0, (0.101 - t % 0.16) * 500))
        if tag == "vowel":
            y *= 0.65 + 0.35 * np.sin(14 * t)
        gain = {"whistle": 0.055, "breath": 0.08, "whisper": 0.14}.get(tag, 0.32)
        x[round(a * SR) : round(b * SR)] = gain * y * signal.windows.tukey(len(y), 0.025)
    return x


def extract(path, a, b):
    sr = sf.info(path).samplerate
    v = read(path, round(a * sr), round((b - a) * sr))[0]
    return signal.resample_poly(v, SR, sr) if sr != SR else v


def fragments(y, on):
    # Compare phase-sensitive short and syllable templates. High similarity
    # only provides evidence for a copy. Processing can destroy it.
    out = {}
    for seconds in (0.06, 0.19):
        n = round(SR * seconds)
        hits = []
        for i, a in enumerate(on):
            v = y[a : a + n]
            if len(v) < n or v.std() < 0.005:
                continue
            for b in on[i + 1 :]:
                if b - a < n + 0.03 * SR:
                    continue
                q = y[b - 720 : b + n + 720].astype(float)
                if len(q) < n:
                    continue
                energy = signal.fftconvolve(q * q, np.ones(n), "valid").clip(1e-8)
                corr = signal.fftconvolve(q, v[::-1].astype(float), "valid") / np.sqrt(
                    energy * (v @ v)
                )
                j = int(corr.argmax())
                hits.append([float(corr[j]), int(a), int(b - 720 + j)])
        out[str(seconds)] = sorted(hits, reverse=True)[:5]
    return out


def main():
    m = Model()
    h = json.loads((D / "dev.json").read_text())["selected"]["h"]
    results = {}
    for name, (k, a, b) in CASES.items():
        if k == "lab":
            y = mix = synth()
            t, x, _ = measure(y, SR)
            p = direct(x)
            backing = np.zeros_like(y)
        else:
            paths = source(k)
            y, mix = [extract(paths[key], a, b) for key in ("lead", "master")]
            backing = extract(paths["backing"], a, b) if "backing" in paths else np.zeros_like(y)
            if sf.info(paths["lead"]).samplerate == SR:
                t, x, p, sr = infer(paths["lead"], a, int(np.ceil(b - a)), direct)
                t = t - round(a * SR)
                mask = t < len(y)
                t, x, p = t[mask], x[mask], p[mask]
            else:
                t, x, _ = measure(y, SR)
                p = direct(x)
        z = m(x, p)
        e9 = [t[ix] for ix in peaks(p[:, :2], direct.h, t[1] / SR)]
        e10 = [t[ix] for ix in peaks(z[:, :2], h, t[1] / SR)]
        level = 10 * np.log10(
            1e-10 + ndimage.uniform_filter1d(y.astype(float) ** 2, 960)[t].clip(0)
        )
        back = 10 * np.log10(
            1e-10 + ndimage.uniform_filter1d(backing.astype(float) ** 2, 2400)[t].clip(0)
        )
        hz = x[:, -3] * 500
        sf.write(D / (name + ".wav"), mix, SR, subtype="FLOAT")
        np.savez(
            D / (name + ".npz"),
            t=t,
            x=x,
            p=p,
            z=z,
            y=y,
            level=level,
            back=back,
            hz=hz,
            on=e10[0],
            off=e10[1],
            old=e9[0],
            oldOff=e9[1],
        )
        summary = []
        for i in np.arange(0, b - a, 0.1):
            ix = (t >= i * SR) & (t < (i + 0.1) * SR)
            if not ix.any():
                continue
            voiced = hz[ix & (hz > 0)]
            summary.append(
                [
                    round(i + a, 3),
                    round(float(level[ix].mean()), 1),
                    round(float(np.median(voiced))) if len(voiced) else 0,
                    *np.round(z[ix, 2:].mean(0), 2),
                    round(float(back[ix].mean()), 1),
                ]
            )
        results[name] = dict(
            rate=SR,
            start=round(a * SR),
            end=round(b * SR),
            e9=[len(u) for u in e9],
            e10=[len(u) for u in e10],
            copies=fragments(y, e10[0]) if name in ("repeats", "eeps", "objections", "lab") else {},
            grid=summary,
        )
        print(name, results[name]["e9"], results[name]["e10"], flush=True)
    save("passages.json", results)


if __name__ == "__main__":
    main()
