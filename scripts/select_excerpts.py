#!/usr/bin/env python3
"""Rank excerpt windows by acoustic criteria only (never by recognition output).

For each song in the registration manifest, slides a window over the lead
and backing vocal stems on the master clock and reports, per window: lead
activity, backing activity, both at once, lead onset rate and sustained
voicing (active frames without nearby onsets). Choosing by these keeps
held-out songs blind to the systems being evaluated.

Usage: select_excerpts.py --manifest FILE --length 75 --names A B ... > windows.json
"""
import argparse
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from register_sources import active, onset_times, probe, read, to_master  # noqa: E402


def song_windows(song, length, stride=5.0):
    master = song["master"]
    rate = master["sampleRate"]
    signals = {}
    for role in ("Vocals", "Backing Vocals"):
        audio, stem_rate = read(song["sources"][role]["path"])
        p, factor = probe(audio, stem_rate)
        del audio
        probe_rate = stem_rate / factor
        segments = [{k: int(round(v * stem_rate / rate / factor)) for k, v in s.items()} for s in song["stemToMaster"]]
        signals[role] = to_master(p, segments, int(master["frames"] / rate * probe_rate))
    lead, backing = signals["Vocals"], signals["Backing Vocals"]
    a, b = active(lead, probe_rate), active(backing, probe_rate)  # 50 ms frames
    onsets = onset_times(lead, probe_rate)
    duration = master["frames"] / rate
    rows = []
    for start in np.arange(0, max(duration - length, 0) + 1e-9, stride):
        f0, f1 = int(start / 0.05), int((start + length) / 0.05)
        la, ba = a[f0:f1], b[f0:f1]
        inside = onsets[(onsets >= start) & (onsets < start + length)]
        near = np.zeros(f1 - f0, bool)
        for t in inside:
            k = int((t - start) / 0.05)
            near[max(0, k - 6):k + 6] = True
        rows.append({"start": round(float(start), 2), "lead": float(la.mean()), "backing": float(ba.mean()),
                     "both": float((la & ba).mean()), "onsetsPerSecond": len(inside) / length,
                     "sustained": float((la & ~near[:la.size]).mean())})
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--length", type=float, default=75.0)
    parser.add_argument("--names", nargs="+", required=True)
    args = parser.parse_args()
    songs = {s["song"]: s for s in json.loads(args.manifest.read_text())["songs"]}
    result = {name: song_windows(songs[name], args.length) for name in args.names}
    print(json.dumps({"length": args.length, "songs": result}))


if __name__ == "__main__":
    main()
