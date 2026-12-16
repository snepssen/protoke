"""E6c: multi-resolution acoustic features and how much boundary evidence each carries.

Feature configurations (hop / analysis window), computed at the stems' native rate:
  2 / 6 ms, 5 / 12 ms, 10 / 25 ms, 20 / 50 ms
A 2 ms hop with a 6 ms window gives fine time placement of a change but poor frequency detail;
a 50 ms window smears any change over ~50 ms regardless of hop.  The hop is NOT the resolution.

Features per configuration:
  rms      broadband level (dB)
  low      80-1000 Hz band level (voiced energy)
  high     4-12 kHz band level (frication, bursts)
  hilo     high - low (frication against voicing)
  flux     positive spectral flux of the log-magnitude spectrum
  flat     spectral flatness (dB; noise-like vs harmonic)
  env      change of the 40-band log-mel envelope (cosine distance between frames one window apart)
plus, once: pYIN voicing probability and F0 (10 ms hop, 64 ms frame).

Evaluation `evidence`: for annotated lead word onsets and offsets, grouped by first / last expected
phone class (eSpeak), take a +/-150 ms window centred on the reference boundary and ask whether the
strongest change (rising for onsets, falling for offsets) lies within 20 / 50 ms of it.  Control: the
same statistic on windows centred on random times at least 80 ms from any annotated boundary.
Evidence = hit rate clearly above the control.  The annotator used a spectrogram, so agreement with
spectral change is partly circular, and the reference itself is not 20 ms-exact.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import librosa
import numpy as np
import soundfile as sf
from scipy.ndimage import uniform_filter1d

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

CONFIGS = ((0.002, 0.006), (0.005, 0.012), (0.010, 0.025), (0.020, 0.050))
FEATS = ("rms", "low", "high", "hilo", "flux", "flat", "env")
FRIC, PLOS, NAS, GLI = set("szfvʃʒθðhç"), set("pbtdkɡgʔ"), set("mnŋɲ"), set("lrɹjwʋɾ")
VOW = set("aeiouæɑɒɔəɛɜɪʊʌyøœɐɚɝ")


def phone_class(p):
    if not p:
        return None
    if p.startswith(("tʃ", "dʒ")) or p.endswith(("tʃ", "dʒ")) and False:
        return "affricate"
    c = p[0]
    return ("fricative" if c in FRIC else "plosive" if c in PLOS else "nasal" if c in NAS
            else "glide" if c in GLI else "vowel" if c in VOW else "other")


def classes(word):
    p = e5_score.ipa(e4.norm(word))
    p = "".join(ch for ch in p if ch not in "ˈˌːˑ.‿")
    if not p:
        return None, None
    first = "affricate" if p.startswith(("tʃ", "dʒ")) else phone_class(p)
    last = "affricate" if p.endswith(("tʃ", "dʒ")) else phone_class(p[-1])
    return first, last


def compute(path, origin):
    x, sr = sf.read(str(path), always_2d=True, dtype="float32")
    x = x.mean(1)
    out = {}
    for hop, win in CONFIGS:
        h, n = int(round(sr * hop)), int(round(sr * win))
        nfft = int(2 ** np.ceil(np.log2(n)))
        S = np.abs(librosa.stft(x, n_fft=nfft, hop_length=h, win_length=n, center=True)) ** 2 + 1e-12
        f = librosa.fft_frequencies(sr=sr, n_fft=nfft)
        db = lambda m: 10 * np.log10(S[m].sum(0) + 1e-12)
        rms = 10 * np.log10(S.sum(0))
        low, high = db((f >= 80) & (f <= 1000)), db((f >= 4000) & (f <= 12000))
        L = np.log(S)
        flux = np.maximum(np.diff(L, axis=1, prepend=L[:, :1]), 0).mean(0)
        flat = 10 * np.log10(np.exp(L.mean(0)) / S.mean(0))
        mel = librosa.feature.melspectrogram(S=S, sr=sr, n_mels=40)
        M = np.log(mel + 1e-10)
        M = M - M.mean(0, keepdims=True)
        M = M / (np.linalg.norm(M, axis=0, keepdims=True) + 1e-9)
        lag = max(1, int(round(win / hop)))
        env = np.zeros(M.shape[1])
        env[lag:] = 1 - (M[:, lag:] * M[:, :-lag]).sum(0)
        t = origin + np.arange(len(rms)) * hop
        out[f"{int(hop * 1000)}"] = {"t": t, "rms": rms, "low": low, "high": high, "hilo": high - low,
                                     "flux": flux, "flat": flat, "env": env}
    y16 = librosa.resample(x, orig_sr=sr, target_sr=16000)
    f0, vflag, vprob = librosa.pyin(y16, fmin=70, fmax=1100, sr=16000, frame_length=1024, hop_length=160)
    out["pitch"] = {"t": origin + np.arange(len(vprob)) * 0.01, "voicing": vprob, "f0": np.nan_to_num(f0)}
    return out


def novelty(sig, hop, kind, name):
    s = uniform_filter1d(sig, max(1, int(round(0.004 / hop))))
    d = np.gradient(s)
    if name in ("flux", "env"):
        return s  # already change measures
    return d if kind == "onset" else -d


def strongest(t, nov, centre, half=0.15):
    i0, i1 = np.searchsorted(t, [centre - half, centre + half])
    if i1 - i0 < 3:
        return None
    return float(t[i0 + int(np.argmax(nov[i0:i1]))])


def load_cache(cache, k, src, cut, origin):
    p = cache / f"{k}-{src}.npz"
    if p.exists():
        z = np.load(p)
        out = {}
        for key in z.files:
            cfg, name = key.split("__")
            out.setdefault(cfg, {})[name] = z[key]
        return out
    feats = compute(cut, origin)
    np.savez_compressed(p, **{f"{cfg}__{n}": v.astype(np.float32) for cfg, d in feats.items() for n, v in d.items()})
    return feats


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--cuts", type=Path, required=True)
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--sources", nargs="+", default=["lead", "master"])
    args = ap.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(6)
    rows = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(f).read_text())
        k = Path(f).parent.name[:2]
        split = "development" if k in e4.DEV else "evaluation"
        origin = ann["start"] - 5.0
        lead = [e for e in ann["events"] if e["source"] in ("lead", "both") and e["kind"] == "word"]
        bounds = sorted([e["songStart"] for e in ann["events"]] + [e["songEnd"] for e in ann["events"]])
        rand = []
        while len(rand) < 300:
            t = rng.uniform(ann["start"] + 0.2, ann["start"] + ann["duration"] - 0.2)
            if min(abs(t - b) for b in bounds) >= 0.08:
                rand.append(t)
        for src in args.sources:
            feats = load_cache(args.cache, k, src, next(args.cuts.glob(f"{k}*")) / f"{src}.wav", origin)
            for cfg, d in feats.items():
                hop = 0.01 if cfg == "pitch" else int(cfg) / 1000
                names = ("voicing",) if cfg == "pitch" else FEATS
                for name in names:
                    for kind in ("onset", "offset"):
                        nov = novelty(d[name], hop, kind, name)
                        key = (split, src, cfg, name, kind)
                        r = rows.setdefault(key, {})
                        for e in lead:
                            fc, lc = classes(e["text"])
                            cls = fc if kind == "onset" else lc
                            ref = e["songStart"] if kind == "onset" else e["songEnd"]
                            p = strongest(d["t"], nov, ref)
                            if p is None or cls is None:
                                continue
                            c = r.setdefault(cls, [0, 0, 0])
                            c[0] += 1
                            c[1] += abs(p - ref) <= 0.02
                            c[2] += abs(p - ref) <= 0.05
                        c = r.setdefault("control", [0, 0, 0])
                        for t in rand:
                            p = strongest(d["t"], nov, t)
                            if p is None:
                                continue
                            c[0] += 1
                            c[1] += abs(p - t) <= 0.02
                            c[2] += abs(p - t) <= 0.05
        print(k, file=sys.stderr)
    out = []
    for (split, src, cfg, name, kind), r in sorted(rows.items()):
        for cls, (n, h20, h50) in r.items():
            out.append({"split": split, "source": src, "hop_ms": cfg, "feature": name, "boundary": kind, "class": cls,
                        "n": n, "hit20": h20 / n if n else None, "hit50": h50 / n if n else None})
    args.out.write_text(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
