"""E5f: selective slower-speed reanalysis of difficult regions.

Triggers (computed without annotations):
  gap    a gap of at least 0.3 s between consecutive baseline (L) words in which the lead stem is
         vocally active for at least half the time (RMS above -45 dBFS in 20 ms frames)
  dense  a 1.5 s span with at least 5 baseline words per second
Each triggered region (padded 0.25 s) is slowed by factor f (0.75 or 0.5) with
  resample  sample-rate reinterpretation (pitch falls with speed)
  stretch   pitch-preserving phase-vocoder time stretch (librosa)
All regions of one excerpt are concatenated with 1 s of silence, transcribed once with
Parakeet (MLX), and every word is mapped back to the master clock exactly through the
piecewise mapping t_master = region_start + (t_slow - clip_start) * f.
New words are inserted only where L has no word; L timings are not moved.
Which trigger/method/factor to keep is chosen on development excerpts only.
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import tempfile
import time

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

RATE = 16000
SHIFT = -0.077


def regions(L, x, origin, trigger):
    hop = 320
    rms = np.sqrt(np.convolve(x ** 2, np.ones(hop) / hop, mode="same")[::hop] + 1e-12)
    active = 20 * np.log10(rms) > -45
    out = []
    W = sorted(L, key=lambda w: w["start"])
    if trigger == "gap":
        for a, b in zip(W, W[1:]):
            if b["start"] - a["end"] >= 0.3:
                f0, f1 = int((a["end"] - origin) * 50), int((b["start"] - origin) * 50)
                if f1 > f0 and active[f0:f1].mean() >= 0.5:
                    out.append((a["end"], b["start"]))
    else:
        starts = np.array([w["start"] for w in W])
        t = starts.min() if len(starts) else 0
        while len(starts) and t < starts.max():
            n = ((starts >= t) & (starts < t + 1.5)).sum()
            if n / 1.5 >= 5:
                out.append((t, t + 1.5))
            t += 0.75
    merged = []
    for s, e in sorted((s - 0.25, e + 0.25) for s, e in out):
        if merged and s <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(e, merged[-1][1]))
        else:
            merged.append((s, e))
    return merged


def slow(seg, f, method):
    if method == "resample":
        return resample_poly(seg, 100, int(round(100 * f))).astype(np.float32)
    import librosa
    return librosa.effects.time_stretch(seg, rate=f).astype(np.float32)


def reanalyse(x, origin, regs, f, method, transcribe):
    pieces, maps, cursor = [], [], 0.0
    gap = np.zeros(RATE, dtype=np.float32)
    for s, e in regs:
        a, b = max(0, int((s - origin) * RATE)), min(len(x), int((e - origin) * RATE))
        if b - a < RATE // 10:
            continue
        y = slow(x[a:b], f, method)
        maps.append((cursor, cursor + len(y) / RATE, s))
        pieces += [y, gap]
        cursor += (len(y) + len(gap)) / RATE
    if not pieces:
        return []
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        sf.write(tmp.name, np.concatenate(pieces), RATE, subtype="FLOAT")
        try:
            words = transcribe.transcribe(tmp.name, "mlx-parakeet", ffmpeg="ffmpeg")
        except Exception as exc:  # Parakeet raises when a batch of regions holds no words
            print("no words:", exc, file=sys.stderr)
            words = []
    out = []
    for w in words:
        for c0, c1, s in maps:
            if c0 <= w["start"] < c1:
                out.append({"text": w["text"].strip(), "start": s + (w["start"] - c0) * f + SHIFT,
                            "end": s + (min(w["end"], c1) - c0) * f + SHIFT, "source": "lead", "role": "slow"})
                break
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--L", type=Path, required=True)
    p.add_argument("--cuts", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    import transcribe
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    refs = {k: e4.reference(a) for k, a in anns.items()}
    L = json.loads(args.L.read_text())
    audio = {}
    for k, ann in anns.items():
        x, sr = sf.read(str(next(args.cuts.glob(f"{k}*")) / "lead.wav"), dtype="float32", always_2d=True)
        audio[k] = resample_poly(x.mean(1), 1, sr // RATE).astype(np.float32) if sr != RATE else x.mean(1)
    results, cost = {}, {}
    for trig in ("gap", "dense"):
        regs = {k: regions(L[k], audio[k], anns[k]["start"] - 5.0, trig) for k in anns}
        for method in ("resample", "stretch"):
            for f in (0.75, 0.5):
                name = f"J slow {trig} {method} {f}"
                t0 = time.time()
                sysd, nreg, slow_sec = {}, 0, 0.0
                for k in sorted(anns):
                    new = reanalyse(audio[k], anns[k]["start"] - 5.0, regs[k], f, method, transcribe)
                    ins = [w for w in new if not any(e4.overlap(w, l) > 0 for l in L[k])]
                    sysd[k] = sorted(L[k] + ins, key=lambda w: w["start"])
                    nreg += len(regs[k])
                    slow_sec += sum(e - s for s, e in regs[k])
                cost[name] = {"seconds": round(time.time() - t0, 1), "regions": nreg,
                              "region_audio_s": round(slow_sec, 1)}
                (args.out / f"{name.replace(' ', '_')}.json").write_text(json.dumps(sysd))
                dev = sum(e5_score.score(sysd[k], refs[k])["word_fix_100"] for k in e4.DEV)
                results[name] = dev
                print(name, cost[name], "dev fixes", dev, file=sys.stderr)
    base = sum(e5_score.score(L[k], refs[k])["word_fix_100"] for k in e4.DEV)
    (args.out / "J_fit_development.json").write_text(json.dumps(
        {"dev_fixes_L": base, "dev_fixes": results, "cost": cost,
         "chosen": min(results, key=results.get)}, indent=1))


if __name__ == "__main__":
    main()
