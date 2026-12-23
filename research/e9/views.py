"""Analysis-only audio views. Every transform returns a map to the untouched clip."""

import subprocess
import tempfile
from pathlib import Path
import numpy as np
from scipy import signal, ndimage, fft
import soundfile as sf
from features import OUT, CFG, measure


def enhance(x, sr, method, ref=None):
    if method == "dry":
        return x
    if method == "filter":
        return signal.sosfiltfilt(
            signal.butter(2, 75, fs=sr, btype="high", output="sos"), x
        ).astype("f")
    if method == "delay":
        # Conservative single-tap prediction. Repeats may be damaged.
        r = signal.correlate(x, x, method="fft")[len(x) - 1 :]
        a, b = round(0.055 * sr), round(0.23 * sr)
        d = a + np.argmax(r[a:b])
        return x - np.pad(x[:-d], (d, 0)) * np.clip(r[d] / (r[0] + 1e-10), 0, 0.45)
    n = 2 * round(0.016 * sr)

    def st(y):
        return signal.stft(y, sr, nperseg=n, noverlap=n * 3 // 4)[2]

    z = st(x)
    m = np.abs(z)
    if method == "noise":
        floor = ndimage.percentile_filter(m, 15, size=(1, 35))
        gain = np.maximum(0.3, 1 - 0.9 * floor / (m + 1e-8))
    elif method == "dereverb":
        late = signal.lfilter([0.14], [1, -0.86], m, axis=1)
        gain = np.maximum(0.35, 1 - 0.55 * np.pad(late[:, :-6], ((0, 0), (6, 0))) / (m + 1e-8))
    elif method == "leak" and ref is not None:
        w = st(ref)
        # Regress complex leakage per bin against the supplied bed. Cap subtraction.
        alpha = (z * w.conj()).sum(1) / ((abs(w) ** 2).sum(1) + 1e-9)
        leak = w * alpha[:, None]
        z = z - leak * np.minimum(1, 0.7 * m / (abs(leak) + 1e-8))
        gain = 1
    elif method in ["harmonic", "residual"]:
        h = ndimage.median_filter(m, size=(1, 13))
        r = ndimage.median_filter(m, size=(11, 1))
        mask = h**2 / (h**2 + r**2 + 1e-15)
        gain = mask if method == "harmonic" else 1 - mask
    else:
        raise ValueError(method)
    return signal.istft(z * gain, sr, nperseg=n, noverlap=n * 3 // 4)[1][: len(x)].astype("f")


def grains(x, sr, factor, method):
    """WSOLA or random-phase spectral overlap-add. Track all contributing grains."""
    wsola = method == "wsola"
    n = 2 * round(sr * {"paul": 0.125, "short": 0.012, "wsola": 0.015}[method])
    h = n // 2
    m = round(len(x) * factor)
    out = np.zeros(m + n + h, dtype="f")
    raw = np.pad(x, (n, 2 * n))
    win = np.hanning(n + 1)[:-1].astype("f")
    rng = np.random.default_rng(CFG["seed"])
    anchors = []
    previous = None
    for i in range(0, m + h, h):
        a = round(i / factor)
        if wsola and i:
            rad = round(0.005 * sr)
            cand = raw[a + h - rad : a + n + rad]
            corr = signal.correlate(cand, previous[h:], mode="valid")
            norm = np.sqrt(
                np.maximum(0, signal.correlate(cand * cand, np.ones(h), mode="valid")) + 1e-10
            )
            a += int(np.argmax(corr / norm)) - rad
        frame = raw[a + h : a + h + n]
        if wsola:
            previous = frame
        else:
            amp = np.abs(fft.rfft(frame * win))
            phase = rng.uniform(-np.pi, np.pi, len(amp))
            frame = fft.irfft(amp * np.exp(1j * phase))
        anchors.append([i, a])
        out[i : i + n] += frame * win
    return out[h : h + m], dict(type=method, grains=anchors, half=h)


def stretch(x, sr, factor, method):
    if method == "original":
        return x, dict(type="original")
    if method in ["wsola", "paul", "short"]:
        return grains(x, sr, factor, method)
    if method == "resample":
        return signal.resample_poly(x, round(2 * factor), 2), dict(type=method)
    if method == "rubberband":
        with tempfile.TemporaryDirectory(dir=OUT) as folder:
            a, b = [Path(folder) / f for f in ("input.wav", "output.wav")]
            sf.write(a, x, sr, subtype="FLOAT")
            subprocess.run(
                ["rubberband", "-2", "-q", "-t", str(factor), str(a), str(b)],
                capture_output=True,
                check=True,
            )
            return sf.read(b, dtype="float32")[0], dict(type=method, opaque=True)
    if method == "phase":
        import librosa

        n = 2 * round(0.023 * sr)
        y = librosa.effects.time_stretch(x, rate=1 / factor, n_fft=n, hop_length=n // 4)
        return y, dict(type=method, phaseHistory=True, window=n)
    raise ValueError(method)


def map_samples(meta, t, n, m):
    """Return point estimates and conservative half-open source support per observation.
    Phase history and opaque algorithms are deliberately given wide bounds.
    """
    centre = np.rint(t * n / m).astype(int)
    lo, hi = centre.copy(), centre + 1
    if "grains" in meta:
        h = meta["half"]
        idx = t // h
        anchors = np.array(meta["grains"])[:, 1]
        a, b = anchors[idx], anchors[idx + 1]
        f = (1 - np.cos(np.pi * (t % h) / h)) / 2
        if meta["type"] == "wsola":
            a = a + t % h
            b = b + t % h - h
            lo = np.minimum(a, b)
            hi = np.maximum(a, b) + 1
        else:
            lo = a - h
            hi = b + h
        centre = np.rint(a * (1 - f) + b * f).astype(int)
    elif meta.get("opaque"):
        lo[:] = 0
        hi[:] = n
    elif meta.get("phaseHistory"):
        lo[:] = 0
        hi += 2 * meta["window"]
    elif meta["type"] == "resample":
        lo -= 12
        hi += 12
    return np.clip(centre, 0, n - 1), np.clip(lo, 0, n), np.clip(hi, 0, n)


def observations(c, method="original", factor=1, fx="dry", order="before", source=None):
    x = c.x if source is None else source
    if method == "features":
        t, X, S = measure(x, c.sr)
        j = np.arange(0, len(t) - 1, 1 / factor)
        a = j.astype(int)
        f = (j - a)[:, None]
        expand = lambda v: ((1 - f) * v[a] + f * v[a + 1]).astype("f")
        return (
            np.arange(len(j)) * t[1],
            expand(X),
            expand(S),
            np.rint(j * t[1]).astype(int),
            dict(
                type=method,
                sourceHop=int(t[1]),
                featureFrames=len(t),
                ratio=factor,
                outputSamples=round(len(x) * factor),
            ),
        )
    if order == "before":
        x = enhance(x, c.sr, fx, c.bed)
    y, meta = stretch(x, c.sr, factor, method)
    if order == "after":
        ref = stretch(c.bed, c.sr, factor, method)[0] if fx == "leak" else None
        y = enhance(y, c.sr, fx, ref)
    t, X, S = measure(y, c.sr)
    mapped, lo, hi = map_samples(meta, t, len(x), len(y))
    meta.update(
        outputSamples=len(y),
        sourceSamples=len(x),
        enhance=fx,
        order=order,
        medianSupportMs=float(np.median(hi - lo) * 1000 / c.sr),
    )
    if fx != "dry":
        meta["enhancementSupport"] = [0, len(x)]
    return t, X, S, mapped, meta
