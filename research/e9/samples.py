"""Split first. Construct on the take clock. No synthesis time is a digital cut label."""

import hashlib
from dataclasses import dataclass
import soundfile as sf
from features import CFG, ROOT, OUT, dump
import numpy as np
from scipy import signal

VOWELS = set("aa ae ah ao aw ax ay eh er ey ih iy ow oy uh uw".split())
FRIC = set("s sh f z v zh th dh hh".split())
PAUSE = {"sil", "sp", "pau"}


@dataclass
class Clip:
    name: str
    group: str
    x: np.ndarray
    sr: int
    events: list  # sample bounds, kind
    bed: np.ndarray | None = None

    def edges(self):
        return [
            np.array(
                [
                    e[i]
                    for e in self.events
                    if e[2] not in PAUSE and 0.025 * self.sr < e[i] < len(self.x) - 0.025 * self.sr
                ],
                dtype=int,
            )
            for i in [0, 1]
        ]


def read(file, start=0, frames=-1):
    x, sr = sf.read(file, start=start, frames=frames, always_2d=True, dtype="float32")
    return x.mean(1), sr


def corpus(split):
    for name in CFG[split]:
        path = OUT / "input" / name
        sr = sf.info(path.with_suffix(".wav")).samplerate
        rows = [
            (round(float(a) * sr), round(float(b) * sr), p)
            for a, b, p in (
                s.split()[:3]
                for s in path.with_suffix(".txt").read_text().splitlines()
                if s.strip()
            )
            if float(b) > float(a)
        ]
        size = CFG["chunkSeconds"] * sr
        for start in range(0, CFG["secondsPerTake"] * sr, size):
            x, _ = read(path.with_suffix(".wav"), start, size)
            if len(x) < size:
                break
            yield Clip(
                f"{name}:{start // sr}",
                name.split("/")[1],
                x,
                sr,
                [(a - start, b - start, p) for a, b, p in rows if a < start + size and b > start],
            )


def bed_signal(n, sr, seed):
    t = np.arange(n) / sr
    rng = np.random.default_rng(seed)
    return (
        0.07 * np.sin(2 * np.pi * 131 * t)
        + 0.06 * np.sin(2 * np.pi * 197 * t)
        + 0.15 * np.exp(-30 * (t % 0.23)) * rng.normal(size=n)
    ).astype("f")


def fixtures(split, save=False):
    records = []
    for i, name in enumerate(CFG["fixture" + split.title()]):
        f = OUT / "takes" / f"{name}.wav"
        if not f.exists():
            f = ROOT / "derived/e6-fixtures/takes" / f.name
        src, sr = read(f)
        rng = np.random.default_rng(CFG["seed"] + i)
        active = np.flatnonzero(abs(src) > 0.09 * abs(src).max())
        for j, gap in enumerate([0, 2, 5, 8, 15, 30, 60]):
            # Different source positions and durations per trial. Repeated and unrelated attacks.
            pieces = []
            events = []
            maps = []
            cursor = round(0.1 * sr)
            pieces.append(np.zeros(cursor))
            for k, ms in enumerate([46, 46, 46, 85, 138, 138, 205]):
                length = round(ms * sr / 1000)
                if k in [0, 3, 4, 6]:
                    a = int(rng.choice(active[active < len(src) - length]))
                b = a + length
                y = src[a:b].copy()
                y *= signal.windows.tukey(len(y), 0.025)
                if k == 2:
                    y *= 0.5
                kind = "repeat" if k in [1, 2, 5] else "cut"
                events.append((cursor, cursor + length, kind))
                maps.append(
                    dict(
                        source=[a, b],
                        dst=[cursor, cursor + length],
                        kind=kind,
                        gain=0.5 if k == 2 else 1,
                    )
                )
                pieces.extend([y, np.zeros(round(sr * gap / 1000))])
                cursor += length + len(pieces[-1])
            x = np.concatenate([*pieces, np.zeros(round(0.1 * sr))])
            bed = bed_signal(len(x), sr, 100 * i + j)
            fx = ["dry", "delay", "distortion", "leak", "overlap", "tail", "dry"][(j + i) % 7]
            lag = round(0.093 * sr)
            if fx == "delay":
                x[lag:] += 0.35 * x[:-lag].copy()
            if fx == "distortion":
                x = np.tanh(6 * x) / 2
            if fx == "leak":
                x += 0.4 * bed
            if fx == "overlap":
                x[lag:] += (
                    0.34 * src[: len(x) - lag]
                    if len(src) >= len(x) - lag
                    else 0.34 * np.resize(src, len(x) - lag)
                )
            if fx == "tail":
                for d in [1, 2, 3]:
                    x[lag * d :] += (0.35**d) * x[: -lag * d].copy()
            key = f"{name}-{gap}-{fx}"
            records.append(
                dict(
                    name=key,
                    rate=sr,
                    sourceTake=name,
                    sha256=hashlib.sha256(f.read_bytes()).hexdigest(),
                    boundaries="digital, before effects",
                    fade="Tukey 0.025",
                    gapMs=gap,
                    delaySamples=lag,
                    processing=fx,
                    bedSeed=100 * i + j,
                    mapping=maps,
                )
            )
            yield Clip(key, "digital", x.astype("f"), sr, events, bed)
    for i, kind in enumerate(
        ["steady", "vibrato", "glide", "warble", "tremolo", "balance", "reverb", "echo", "backing"]
    ):
        sr = 44100
        t = np.arange(sr) / sr
        f = {"train": 142, "dev": 205, "test": 267}[split] + i
        pitch = f + {
            "glide": 120 * t,
            "vibrato": 10 * np.sin(35 * t),
            "warble": 25 * np.sin(18 * t) * np.sin(35 * t),
        }.get(kind, 0)
        ph = 2 * np.pi * np.cumsum(pitch + 0 * t) / sr
        x = (
            sum(
                np.sin(h * ph) / h * (1 + 0.8 * np.sin(16 * t + h) if kind == "balance" else 1)
                for h in range(1, 11)
            )
            * 0.25
        )
        if kind == "tremolo":
            x *= 0.6 + 0.38 * np.cos(40 * t)
        if kind == "echo":
            x[7000:] += 0.5 * x[:-7000].copy()
        if kind == "reverb":
            x *= np.exp(-5 * t)
        if kind == "backing":
            x += 0.08 * np.sin(ph * 1.25) * np.sin(5 * t)
        records.append(dict(name=kind, rate=sr, syntheticF0=f, split=split))
        yield Clip(kind, "sustain", x.astype("f"), sr, [(0, sr, "aa")])
    if save:
        dump("fixtures-" + split + ".json", records)


def clips(split):
    yield from corpus(split)
    yield from fixtures(split, True)
