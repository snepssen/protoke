#!/usr/bin/env python3
"""Create occurrence-labelled, deterministic transformations of the Voice Forge take."""
import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import wave

import numpy as np


@dataclass(frozen=True)
class Edit:
    start: int
    end: int
    operation: str
    source_start: int = 0
    source_end: int = 0
    source_word: int | None = None
    unit: str = "fragment"
    speed: float = 1.0
    gain: float = 1.0
    phrase_last_word: int | None = None
    effect: str | None = None
    source_recording: str | None = None


def read_wav(path):
    with wave.open(str(path), "rb") as f:
        if f.getnchannels() != 1 or f.getsampwidth() != 3:
            raise ValueError("The fixture requires Voice Forge's mono 24-bit WAV.")
        rate = f.getframerate()
        raw = np.frombuffer(f.readframes(f.getnframes()), np.uint8).reshape(-1, 3).astype(np.int32)
    raw = raw[:, 0] + (raw[:, 1] << 8) + (raw[:, 2] << 16)
    return (raw ^ 0x800000) - 0x800000, rate


def write_wav(path, rate, samples):
    pcm = np.rint(samples).clip(-8388608, 8388607).astype(np.int32)
    data = np.column_stack((pcm, pcm >> 8, pcm >> 16)).astype(np.uint8).tobytes()
    with wave.open(str(path), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(3)
        file.setframerate(rate)
        file.writeframes(data)


def transform(samples, edit, rate):
    positions = np.arange(0, len(samples), edit.speed)
    if edit.effect == "varying-rate":
        # Vary local playback rate while preserving the transformed length.
        phase = np.linspace(0, 4 * np.pi, len(positions))
        progress = np.cumsum(1 + 0.25 * np.sin(phase))
        positions = (progress - progress[0]) * positions[-1] / (progress[-1] - progress[0])
    payload = np.interp(positions, np.arange(len(samples)), samples) * edit.gain
    if edit.effect == "filtered-gated-drive":
        payload = np.convolve(payload, np.ones(7) / 7, mode="same")
        scale = max(np.max(np.abs(payload)), 1.0)
        payload = scale * np.tanh(2.5 * payload / scale)
        payload *= 0.3 + 0.7 * (np.arange(len(payload)) % round(rate * 0.04) < round(rate * 0.025))
    return payload


def create(destination, pcm, reference, edits, hidden_words=(), bad_anchor=None, anchor_perturbations=None, external=None):
    destination.mkdir()
    original = reference["source"].split()
    intervals = [(word["start"], word["end"]) for word in reference["words"]]
    rate = reference["sampleRate"]
    source_indices = {i: j for j, i in enumerate(i for i in range(len(original)) if i not in hidden_words)}
    position = 0
    written_lines = []
    for line in reference["source"].splitlines():
        count = len(line.split())
        written_lines.append(" ".join(original[i] for i in range(position, position + count) if i in source_indices))
        position += count
    source = "\n".join(written_lines)
    (destination / "source.txt").write_text(source)
    parts, events, manifest = [], [], []
    cursor, written = 0, 0
    for edit in sorted(edits, key=lambda e: (e.start, e.end)):
        if not cursor <= edit.start <= edit.end <= len(pcm):
            raise ValueError("Edits must be ordered in the original sample clock.")
        parts.append(pcm[cursor:edit.start])
        written += edit.start - cursor
        source_pcm, source_intervals = (pcm, intervals) if edit.source_recording is None else external[edit.source_recording]
        source_slice = source_pcm[edit.source_start:edit.source_end]
        if edit.operation == "gap":
            payload = np.zeros(edit.source_end, dtype=np.int32)
        elif edit.operation in {"omit", "truncate"}:
            payload = np.array([], dtype=np.int32)
        elif edit.operation == "echo":
            payload = pcm[edit.start:edit.end].astype(float) + source_slice * edit.gain
            events.append((written, written + len(payload), "possibleEcho", edit.unit, [edit.source_word]))
        elif edit.operation == "stretch":
            payload = transform(source_slice, edit, rate)
        elif edit.operation == "repeat":
            payload = transform(source_slice, edit, rate)
            if edit.phrase_last_word is not None:
                indices = list(range(edit.source_word, edit.phrase_last_word + 1))
                lo = written + source_intervals[indices[0]][0] - edit.source_start
                hi = written + source_intervals[indices[-1]][1] - edit.source_start
                events.append((lo, hi, "repeated", edit.unit, indices))
            else:
                events.append((written, written + len(payload), "repeated", edit.unit, [edit.source_word]))
        else:
            raise ValueError(f"Unknown edit operation {edit.operation}")
        manifest.append({**vars(edit), "output": [written, written + len(payload)]})
        parts.append(payload)
        written += len(payload)
        cursor = edit.end
    parts.append(pcm[cursor:])
    output = np.concatenate(parts)

    def maps(position, after_insert):
        shift = 0
        for e in manifest:
            if e["end"] < position or (e["end"] == position and (after_insert or e["start"] < e["end"])):
                shift += e["output"][1] - e["output"][0] - (e["end"] - e["start"])
        return position + shift

    omitted = []
    for i, (start, end) in enumerate(intervals):
        if any(e.operation == "omit" and e.start <= start and end <= e.end for e in edits):
            if i in source_indices:
                omitted.append(source_indices[i])
            continue
        category = "added" if i in hidden_words else "matched"
        if any(e.operation == "truncate" and e.source_word == i for e in edits):
            category = "partial"
        events.append((maps(start, True), maps(end, False), category, "word", [i]))
    events.sort()
    measured = [{"start": lo, "end": hi, "kind": kind, "unit": unit,
                 "sourceIndices": [source_indices[i] for i in indices if i in source_indices],
                 **({"text": original[indices[0]]} if kind == "added" else {}),
                 "toleranceSamples": round(rate * 0.15)}
                for lo, hi, kind, unit, indices in events]
    assert all(0 <= event["start"] < event["end"] <= len(output) for event in measured)
    data = {"sampleRate": rate, "sampleCount": len(output), "events": measured,
            "omittedIndices": omitted, "badAnchor": bad_anchor, "edits": manifest}
    if anchor_perturbations:
        data["anchorPerturbations"] = anchor_perturbations
    (destination / "transform.json").write_text(json.dumps(data, indent=2))
    write_wav(destination / "fixture.wav", rate, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--speech", type=Path, required=True)
    parser.add_argument("--reference", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rapid-speech", type=Path, help="Optional independently rendered faster Voice Forge take.")
    parser.add_argument("--rapid-reference", type=Path)
    parser.add_argument("--enhancement-controls", action="store_true")
    args = parser.parse_args()
    reference = json.loads(args.reference.read_text())
    pcm, rate = read_wav(args.speech)
    if rate != reference["sampleRate"] or len(pcm) != reference["sampleCount"]:
        raise ValueError("The take and its reference have different timebases.")
    if len(reference["words"]) != 66 or len(reference["phrases"]) != 8:
        raise ValueError("Use the eight-phrase Voice Forge benchmark fixture.")
    labels = reference["words"]
    def span(i):
        return labels[i]["start"], labels[i]["end"]
    a, b = span(9)
    first, _ = span(0)
    # The added example is word 27 from the spoken take. The written fixture
    # leaves it out, and the transformed recording also drops word 9.
    args.output.mkdir()
    create(args.output / "exact", pcm, reference, [])
    create(args.output / "insert-delete", pcm, reference,
           [Edit(a, b, "omit"), Edit(first, first, "gap", source_end=rate * 3)], hidden_words=(27,), bad_anchor=2)
    a, b = span(20)
    n = min(round(rate * 0.085), (b - a) // 2)
    create(args.output / "chops", pcm, reference,
           [Edit(a, a, "repeat", a, a+n, 20, gain=gain) for gain in (0.82, 1.0, 1.1)]
           + [Edit(b, b, "repeat", a, b, 20, unit="word")])
    a, b = span(6)
    echo = reference["phrases"][0]["end"]
    length = min(b - a, round(rate * 0.095))
    create(args.output / "echo-and-warp", pcm, reference,
           [Edit(echo, echo+length, "echo", a, a+length, 6, gain=0.24),
            Edit(echo+length, echo+length, "repeat", a, a+length, 6, speed=0.82)])
    phrase = reference["phrases"][2]
    start, end = phrase["start"], phrase["end"]
    phrase_word = phrase["firstWord"]
    last_phrase_word = reference["phrases"][3]["firstWord"] - 1
    create(args.output / "repeated-line", pcm, reference,
           [Edit(end, end, "gap", source_end=rate * 2),
            Edit(end, end, "repeat", start, end, phrase_word, unit="phrase", phrase_last_word=last_phrase_word)])
    omit = reference["phrases"][3]
    create(args.output / "changed-lines", pcm, reference,
           [Edit(omit["start"], omit["end"], "omit")], hidden_words=range(50, 57))
    create(args.output / "repeat-after-long-gap", pcm, reference,
           [Edit(end, end, "gap", source_end=rate * 8),
            Edit(end, end, "repeat", start, end, phrase_word, unit="phrase", phrase_last_word=last_phrase_word)])
    a, b = span(31)
    start, stop = a + (b - a) * 2 // 5, a + (b - a) * 3 // 5
    c, d = span(43)
    create(args.output / "sustained-and-truncated", pcm, reference,
           [Edit(start, stop, "stretch", start, stop, 31, speed=0.16, effect="varying-rate"),
            Edit(c + (d - c) * 3 // 5, d, "truncate", source_word=43)])
    a, b = span(20)
    n = min(round(rate * 0.11), (b - a) // 2)
    create(args.output / "modulated-chops", pcm, reference,
           [Edit(a, a, "repeat", a, a+n, 20, speed=speed, gain=gain, effect="filtered-gated-drive")
            for speed, gain in ((1.0, 0.9), (0.89, 0.75), (1.12, 0.85), (0.78, 0.9), (1.0, 1.0))])
    if args.enhancement_controls:
        create(args.output / "perturbed-asr-boundaries", pcm, reference, [], anchor_perturbations={
            "1": {"onsetMs": 135}, "4": {"offsetMs": -110}, "15": {"drop": True},
            "30": {"onsetMs": -125, "offsetMs": 80}, "37": {"onsetMs": 250}, "57": {"offsetMs": 100},
        })
        c, d = span(31)
        middle = c + (d - c) // 2
        stretch = rate // 13
        create(args.output / "sustained-without-repeat", pcm, reference,
               [Edit(middle, middle + stretch, "stretch", middle, middle + stretch, 31, speed=0.16, effect="varying-rate")])
    if args.rapid_speech or args.rapid_reference:
        if not (args.rapid_speech and args.rapid_reference):
            parser.error("--rapid-speech requires its corresponding --rapid-reference.")
        rapid_pcm, rapid_rate = read_wav(args.rapid_speech)
        rapid = json.loads(args.rapid_reference.read_text())
        if rapid_rate != rapid["sampleRate"] or len(rapid_pcm) != rapid["sampleCount"] or rapid["source"] != reference["source"]:
            raise ValueError("The rapid take must be an independently rendered version of this same fixture.")
        create(args.output / "rapid-voice-forge", rapid_pcm, rapid, [])
        phrase = rapid["phrases"][2]
        insert = reference["phrases"][2]["end"]
        external = {"rapid-voice-forge": (rapid_pcm, [(word["start"], word["end"]) for word in rapid["words"]])}
        create(args.output / "resynthesised-line", pcm, reference,
               [Edit(insert, insert, "gap", source_end=rate * 4),
                Edit(insert, insert, "repeat", phrase["start"], phrase["end"], phrase["firstWord"], unit="phrase",
                     phrase_last_word=rapid["phrases"][3]["firstWord"] - 1, source_recording="rapid-voice-forge")],
               external=external)


if __name__ == "__main__":
    main()
