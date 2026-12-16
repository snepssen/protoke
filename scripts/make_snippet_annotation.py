#!/usr/bin/env python3
"""Turn an excerpt annotation task into short phrase snippets with a timeline editor.

Cuts the excerpt into 2.5-6 s snippets at the quietest moments between
suggested words, and writes an offline page that shows one snippet at a time:
lead and backing lanes with spectrogram and level, word blocks whose edges are
dragged to set boundaries, keyboard-driven labelling and playback of master,
lead or backing. Work is kept in the browser between visits and exported as
JSON on the master's clock. Audio is embedded (FLAC) so the page works when
opened from Finder. Suggested words come from the existing task's Parakeet
pre-fill; every row records whether it was a suggestion, edited or rejected.

Usage: make_snippet_annotation.py --from-task DIR [--output DIR]
"""
import argparse
import base64
import io
import json
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import stft

PAD, SHORTEST, LONGEST, COLS, BANDS = 0.3, 2.5, 6.0, 1100, 64
PAGE = (Path(__file__).with_name("snippet_annotation.html")).read_text


def excerpt(path, start, duration):
    rate = sf.info(str(path)).samplerate
    audio, _ = sf.read(str(path), start=int(round(start * rate)), frames=int(round(duration * rate)),
                       dtype="float32", always_2d=True)
    return audio, rate


def segment(lead, backing, rate, words, duration):
    hop = int(rate * 0.02)
    frames = min(len(lead), len(backing)) // hop
    energy = sum(np.sqrt((x[:frames * hop].reshape(frames, hop) ** 2).mean(1)) for x in (lead, backing)) + 1e-9
    db = 20 * np.log10(energy / energy.max())
    times = np.arange(frames) * 0.02
    cost = db.copy()
    for w in words:  # never cut through a suggested word
        cost[(times > w["start"] + 0.03) & (times < w["end"] - 0.03)] += 60
    cuts, position = [0.0], 0.0
    while duration - position > LONGEST:
        window = np.where((times >= position + SHORTEST) & (times <= min(position + LONGEST, duration - SHORTEST)))[0]
        position = float(times[window[np.argmin(cost[window])]])
        cuts.append(position)
    cuts.append(duration)
    keep = []
    for a, b in zip(cuts, cuts[1:]):
        inside = (times >= a) & (times < b)
        if (db[inside] > -35).mean() >= 0.05 or any(a <= (w["start"] + w["end"]) / 2 < b for w in words):
            keep.append((a, b))
    return keep


def spectrogram(x, rate):
    f, t, z = stft(x, rate, nperseg=1024, noverlap=1024 - 192, boundary=None, padded=False)
    power = np.abs(z) ** 2
    edges = np.geomspace(90, 12000, BANDS + 1)
    rows = []
    for lo, hi in zip(edges, edges[1:]):
        inside = (f >= lo) & (f < hi)
        rows.append(power[inside].mean(0) if inside.any() else power[np.argmin(abs(f - np.sqrt(lo * hi)))])
    db = 10 * np.log10(np.stack(rows) + 1e-12)
    top = np.percentile(db, 99.7)
    return t, np.clip((db - (top - 70)) / 70, 0, 1)


def flac(audio, rate):
    buffer = io.BytesIO()
    sf.write(buffer, audio, rate, format="FLAC", subtype="PCM_16")
    return "data:audio/flac;base64," + base64.b64encode(buffer.getvalue()).decode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--from-task", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    output = args.output or args.from_task
    text = (args.from_task / "task.js").read_text()
    task = json.loads(text[text.index("=") + 1:].rstrip().rstrip(";"))
    start, duration = task["start"], task["duration"]
    master, rate = excerpt(task["sources"]["master"]["path"], start, duration)
    lanes = {}
    for lane in ("lead", "backing"):
        audio, lane_rate = excerpt(task["sources"][lane]["path"], start, duration)
        assert lane_rate == rate, "registered stems share the master's rate"
        lanes[lane] = audio.mean(axis=1)
    words = [{k: w[k] for k in ("text", "start", "end", "source")} for w in task["prefill"]]
    spans = segment(lanes["lead"], lanes["backing"], rate, words, duration)
    level = {lane: float(np.abs(x).max()) or 1.0 for lane, x in lanes.items()}
    specs = {lane: spectrogram(x, rate) for lane, x in lanes.items()}
    snippets = []
    for a, b in spans:
        lo, hi = max(0.0, a - PAD), min(duration, b + PAD)
        s0, s1 = int(round(lo * rate)), int(round(hi * rate))
        item = {"a": round(a, 3), "b": round(b, 3), "lo": round(lo, 3), "hi": round(hi, 3), "cols": COLS,
                "audio": {"master": flac(master[s0:s1], rate)}, "peaks": {}, "spec": {}}
        grid = np.linspace(lo, hi, COLS)
        for lane, x in lanes.items():
            item["audio"][lane] = flac(x[s0:s1], rate)
            item["peaks"][lane] = [round(float(np.sqrt(np.abs(c).max() / level[lane])), 3) if len(c) else 0
                                   for c in np.array_split(x[s0:s1], COLS)]
            t, s = specs[lane]
            image = np.stack([np.interp(grid, t, row) for row in s])[::-1]  # high frequencies on top
            item["spec"][lane] = base64.b64encode((image * 255).astype(np.uint8).tobytes()).decode()
        snippets.append(item)
    data = {k: task[k] for k in ("name", "slug", "start", "duration", "masterRate", "sources", "lyrics")}
    data.update(prefill=words, prefillEngine=task.get("prefillEngine"), snippets=snippets)
    output.mkdir(parents=True, exist_ok=True)
    (output / "snippets.js").write_text("const D=" + json.dumps(data, ensure_ascii=True) + ";\n")
    (output / "Annotate.html").write_text(PAGE())
    lengths = [b - a for a, b in spans]
    print(f"{task['name']}: {len(spans)} snippets, {min(lengths):.1f}-{max(lengths):.1f} s, "
          f"{(output / 'snippets.js').stat().st_size / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
