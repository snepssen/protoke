#!/usr/bin/env python3
"""Write analysis copies of supplied stems on their master's clock.

Reads the manifest from register_sources.py and, for each requested song,
writes the lead vocal, the backing vocal and their sum with the recorded
stem-to-master map applied: the master's length and sample rate, a removed
span cut out, an extra tail dropped. The originals are never modified; these
derived copies exist so that tools expecting a sample-aligned stem can read
them. 24-bit PCM, no normalisation, no gain change.

Usage: make_registered_sources.py --manifest FILE --output DIR --names A B ...
"""
import argparse
import json
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly


def on_master(path, segments, master):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    if rate != master["sampleRate"]:
        from fractions import Fraction
        ratio = Fraction(master["sampleRate"], rate)
        audio = resample_poly(audio, ratio.numerator, ratio.denominator, axis=0).astype(np.float32)
    out = np.zeros((master["frames"], audio.shape[1]), dtype=np.float32)
    for seg in segments:
        a, b, offset = seg["stemStart"], min(seg["stemEnd"], audio.shape[0]), seg["masterOffset"]
        lo, hi = max(0, a + offset), min(master["frames"], b + offset)
        if hi > lo:
            out[lo:hi] = audio[lo - offset:hi - offset]
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--names", nargs="+", required=True)
    args = parser.parse_args()
    songs = {s["song"]: s for s in json.loads(args.manifest.read_text())["songs"]}
    written = {}
    for name in args.names:
        song = songs[name]
        master, segments = song["master"], song["stemToMaster"]
        folder = args.output / name
        folder.mkdir(parents=True, exist_ok=True)
        lead = on_master(song["sources"]["Vocals"]["path"], segments, master)
        backing = on_master(song["sources"]["Backing Vocals"]["path"], segments, master)
        outputs = {"lead": lead, "backing": backing, "lead+backing": lead + backing}
        written[name] = {}
        for role, audio in outputs.items():
            target = folder / f"{role}.wav"
            peak = float(np.abs(audio).max())
            sf.write(target, audio, master["sampleRate"], subtype="PCM_24")
            written[name][role] = {"path": str(target), "peak": peak, "clipped": peak > 1.0}
        print(name, {r: round(v["peak"], 3) for r, v in written[name].items()}, flush=True)
    (args.output / "registered.json").write_text(json.dumps(
        {"manifest": str(args.manifest), "songs": written}, indent=1))


if __name__ == "__main__":
    main()
