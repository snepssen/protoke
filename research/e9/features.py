"""Centred source-rate observations. Frames are always indexed by integer PCM samples."""

from functools import lru_cache
import json
import os
from pathlib import Path
import numpy as np
from scipy import fft, ndimage, signal
from stemforge_worker.analysis import pitch_track

ROOT = Path(os.environ["PROTOKE_RESEARCH_ROOT"])
OUT = Path(os.environ.get("E9_DIR", ROOT / "runs/e9"))
CFG = json.loads(Path(__file__).with_name("config.json").read_text())


def dump(name, obj):
    def convert(x):
        return x.tolist() if isinstance(x, np.ndarray) else x.item()

    (OUT / name).write_text(json.dumps(obj, default=convert, allow_nan=False, indent=1))


def geometry(rate, ms):
    n = 2 * round(rate * ms / 2000)
    return n, fft.next_fast_len(n, real=True)


def spectrum(x, sr, ms, centres, pad=1, reassign=False):
    """Power per bin. Reassignment deposits energy on a uniform grid, no image interpolation."""
    n, k = geometry(sr, ms)
    k *= pad
    padded = np.pad(x, n // 2)
    frames = np.lib.stride_tricks.sliding_window_view(padded, n)[centres]
    w = signal.windows.hann(n, sym=False).astype("f")
    z = fft.rfft(frames * w, k)
    power = abs(z) ** 2 * (2 / (k * (w @ w)))
    if reassign:
        inv = z.conj() / (abs(z) ** 2 + 1e-12)
        dt = (fft.rfft(frames * (w * (np.arange(n, dtype="f") - n // 2)), k) * inv).real
        df = -(fft.rfft(frames * np.gradient(w), k) * inv).imag * k / (2 * np.pi)
        stride = max(1, centres[1] - centres[0]) if len(centres) > 1 else 1
        i = np.rint(np.arange(len(z))[:, None] + dt / stride).astype(int)
        j = np.rint(np.arange(z.shape[1]) + df).astype(int)
        valid = (i >= 0) & (i < len(z)) & (j >= 0) & (j < z.shape[1]) & (abs(dt) < n // 2)
        out = np.zeros_like(power)
        np.add.at(out, (i[valid], j[valid]), power[valid])
        power = out
    return fft.rfftfreq(k, 1 / sr), power


@lru_cache(40)
def melbank(sr, k, width=20):
    freqs = fft.rfftfreq(k, 1 / sr)
    edges = 700 * np.expm1(np.linspace(0, np.log1p(min(10000, sr / 2) / 700), width + 2))
    t = np.interp(freqs, edges, np.arange(len(edges)))
    return np.maximum(0, 1 - abs(t[:, None] - np.arange(1, width + 1))).astype("f")


def pitch(x, sr, centres):
    # Stem Forge YIN uses the first 800 samples of each 16k frame as reference.
    f0, step, _ = pitch_track(x, sr)
    idx = np.round((centres / sr - 0.025) / step).astype(int)
    return np.nan_to_num(f0[np.clip(idx, 0, len(f0) - 1)]) if len(f0) else np.zeros(len(idx))


def db(x):
    return 10 * np.log10(x + 1e-14)


def adjacent(a, shift):
    return a[np.clip(np.arange(len(a)) + shift, 0, len(a) - 1)]


def one(x, sr, ms, t):
    f, p = spectrum(x, sr, ms, t)
    total = p.sum(1)
    level = db(total)
    ref = np.percentile(level, 95)
    bands = [
        db(p[:, (f >= a) & (f < b)].sum(1))
        for a, b in [(60, 1000), (1000, 4000), (4000, 10000), (10000, 24001)]
    ]
    flat = db(p[:, 1:]).mean(1) - db(p[:, 1:].mean(1))
    m = db(p @ melbank(sr, (len(f) - 1) * 2))
    m = np.maximum(m, ref - 75)
    # Bidirectional change relative to nearby frequencies, with gain-independent shape.
    delta = max(1, round(6 / CFG["hopMs"]))
    left, right = adjacent(m, -delta), adjacent(m, delta)

    def novelty(a, b):
        return np.maximum(0, a - ndimage.maximum_filter1d(b, 3, axis=1)).mean(1)

    up, down = novelty(right, left), novelty(left, right)
    shape = np.std(right - left, axis=1)
    flux = np.maximum(0, right - left).mean(1)
    gate = np.clip(
        (np.maximum(adjacent(level, delta), adjacent(level, -delta)) - ref + 56) / 20, 0, 1
    )
    base = (
        np.array([0.6 * up + 0.15 * down + 0.5 * shape, 0.6 * down + 0.15 * up + 0.5 * shape]).T
        * gate[:, None]
    )
    data = np.column_stack(
        [
            np.maximum(-80, level - ref),
            flat,
            up,
            down,
            flux,
            shape,
            *[np.maximum(-90, b - ref) for b in bands],
            m - ref,
        ]
    )
    return data, base


def measure(x, sr, windows=None):
    hop = round(sr * CFG["hopMs"] / 1000)
    t = np.arange(0, len(x), hop)
    rows, bases = zip(*(one(x, sr, w, t) for w in windows or CFG["modelMs"]))
    hz = pitch(x, sr, t)
    voiced = (hz > 0).astype(float)
    notes = 12 * np.log2(np.maximum(55, hz) / 110)
    speed = (adjacent(notes, 4) - adjacent(notes, -4)) * adjacent(voiced, 4) * adjacent(voiced, -4)
    return (
        t,
        np.column_stack([*rows, voiced, hz / 500, speed, np.abs(speed)]).astype("f"),
        np.mean(bases, axis=0),
    )


def peaks(scores, threshold, step, distance=0.028):
    return [
        signal.find_peaks(
            ndimage.gaussian_filter1d(col, 0.004 / step),
            height=threshold,
            distance=max(1, distance / step),
        )[0]
        for col in scores.T
    ]
