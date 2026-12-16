#!/usr/bin/env python3
"""Register independently exported stems on their master's sample clock.

Nothing is resampled, trimmed or rewritten. Each source gets a piecewise
stem-to-master time map plus provenance (path, SHA-256, format), so every
later observation made on a stem can be expressed on the master timeline.

Suno renders its stems apart from its master and the stems can carry one
extra span that the master does not contain. The splice detector is ported
from Stem Forge (worker/stemforge_worker/alignment.py, MIT, same author):
there it removes the span before mixing; here the span is only recorded.

Also measured, as evidence rather than truth:
- per-window agreement between the registered stem sum and the master;
- overlap between the lead and backing vocal stems (leakage or real doubling);
- how Suno's vocal MIDI note onsets relate to the vocal stem's onsets.

Usage: register_sources.py --stems DIR --production DIR --output FILE [--names A B ...]
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys

import numpy as np
import soundfile as sf
from scipy.signal import butter, resample_poly, sosfiltfilt

ALIASES = {"07 Little oddball": "Little oddball", "10 Always": "Always"}
PROBE_RATE = 6000
WINDOW_S = 2.0


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 22), b""):
            digest.update(block)
    return digest.hexdigest()


def describe(path):
    info = sf.info(str(path))
    return {"path": str(path), "sha256": sha256(path), "sampleRate": info.samplerate,
            "channels": info.channels, "frames": info.frames, "subtype": info.subtype}


def read(path):
    audio, rate = sf.read(str(path), dtype="float32", always_2d=True)
    return audio.T, rate


def probe(audio, rate):
    """Mono, band-limited and decimated: enough for timing, small in memory."""
    factor = max(1, rate // PROBE_RATE)
    sos = butter(3, [150, min(2400, rate / factor * 0.4)], "bandpass", fs=rate / factor, output="sos")
    return sosfiltfilt(sos, resample_poly(audio.mean(axis=0), 1, factor)), factor


def correlation(a, b):
    energy = np.linalg.norm(a) * np.linalg.norm(b)
    return float(np.dot(a, b) / energy) if energy > 0 else 0.0


def extra_span(master, stems, factor, rate):
    """(start, length) of one extra stem span in source samples, or None. Ported from Stem Forge."""
    frames, gap = master.size, stems.size - master.size
    probe_rate = rate / factor
    if not probe_rate * 0.02 <= gap <= probe_rate * 2 or frames < probe_rate * 10:
        return None
    before, after = stems[:frames], stems[gap:gap + frames]
    window = int(WINDOW_S * probe_rate)
    stride = max(window // 2, frames // 120)
    anchors = []
    for start in range(0, frames - window + 1, stride):
        x = master[start:start + window]
        if np.linalg.norm(x) / np.sqrt(window) < 0.001:
            continue
        left, right = correlation(x, before[start:start + window]), correlation(x, after[start:start + window])
        if max(left, right) >= 0.65 and abs(left - right) >= 0.18:
            anchors.append((start, right > left))
    unshifted = [s for s, shifted in anchors if not shifted]
    shifted = [s for s, shifted in anchors if shifted]
    if min(len(unshifted), len(shifted)) < 2 or unshifted[-1] >= shifted[0]:
        return None
    lo, hi = unshifted[-1], shifted[0] + window
    if hi - lo > probe_rate * 10:
        return None

    def error(probed, anchor):
        span = slice(anchor, anchor + window)
        source = probed[span]
        gain = np.dot(source, master[span]) / np.dot(source, source)
        return (master[lo:hi] - probed[lo:hi] * gain) ** 2

    cost = np.cumsum(error(before, lo) - error(after, shifted[0]))
    return (lo + int(np.argmin(cost)) + 1) * factor


def time_map(splice, stem_frames):
    """Stem-sample segments with the offset that puts them on the master clock."""
    if splice is None:
        return [{"stemStart": 0, "stemEnd": stem_frames, "masterOffset": 0}]
    cut, length = splice
    return [{"stemStart": 0, "stemEnd": cut, "masterOffset": 0},
            {"stemStart": cut + length, "stemEnd": stem_frames, "masterOffset": -length}]


def to_master(signal, segments, frames):
    out = np.zeros(frames, dtype=signal.dtype)
    for seg in segments:
        a, b, off = seg["stemStart"], min(seg["stemEnd"], signal.size), seg["masterOffset"]
        lo, hi = max(0, a + off), min(frames, b + off)
        if hi > lo:
            out[lo:hi] = signal[lo - off:hi - off]
    return out


def windowed(a, b, probe_rate, gate=0.001):
    window = int(WINDOW_S * probe_rate)
    values = []
    for start in range(0, min(a.size, b.size) - window + 1, window):
        x, y = a[start:start + window], b[start:start + window]
        if np.linalg.norm(x) / np.sqrt(window) >= gate:
            values.append(correlation(x, y))
    return np.array(values)


def active(signal, probe_rate, threshold_db=-45.0):
    hop = int(0.05 * probe_rate)
    frames = signal[:signal.size // hop * hop].reshape(-1, hop)
    rms = np.sqrt((frames ** 2).mean(axis=1)) + 1e-12
    return 20 * np.log10(rms / (rms.max() or 1)) > threshold_db


def midi_notes(path):
    """Note-on times (seconds) from a standard MIDI file, honouring tempo changes."""
    data = Path(path).read_bytes()
    if data[:4] != b"MThd":
        return []
    division = struct.unpack(">H", data[12:14])[0]
    position, events = 14, []
    while position < len(data):
        kind, length = data[position:position + 4], struct.unpack(">I", data[position + 4:position + 8])[0]
        chunk, position = data[position + 8:position + 8 + length], position + 8 + length
        if kind != b"MTrk":
            continue
        tick, i, status = 0, 0, 0
        while i < len(chunk):
            delta = 0
            while True:
                byte = chunk[i]; i += 1
                delta = (delta << 7) | (byte & 0x7F)
                if byte < 0x80:
                    break
            tick += delta
            if chunk[i] >= 0x80:
                status = chunk[i]; i += 1
            if status == 0xFF:
                meta, i = chunk[i], i + 1
                size = 0
                while True:
                    byte = chunk[i]; i += 1
                    size = (size << 7) | (byte & 0x7F)
                    if byte < 0x80:
                        break
                if meta == 0x51:
                    events.append((tick, "tempo", int.from_bytes(chunk[i:i + 3], "big")))
                i += size
            elif status in (0xF0, 0xF7):
                size = 0
                while True:
                    byte = chunk[i]; i += 1
                    size = (size << 7) | (byte & 0x7F)
                    if byte < 0x80:
                        break
                i += size
            else:
                kind_nibble = status & 0xF0
                width = 1 if kind_nibble in (0xC0, 0xD0) else 2
                values = chunk[i:i + width]; i += width
                if kind_nibble == 0x90 and len(values) == 2 and values[1] > 0:
                    events.append((tick, "on", values[0]))
    events.sort(key=lambda e: (e[0], e[1] != "tempo"))
    seconds, last_tick, tempo, notes = 0.0, 0, 500000, []
    for tick, kind, value in events:
        seconds += (tick - last_tick) * tempo / 1e6 / division
        last_tick = tick
        if kind == "tempo":
            tempo = value
        else:
            notes.append(seconds)
    return notes


def onset_times(signal, probe_rate):
    hop = int(0.01 * probe_rate)
    frames = signal[:signal.size // hop * hop].reshape(-1, hop)
    energy = np.log1p(100 * np.sqrt((frames ** 2).mean(axis=1)))
    flux = np.maximum(np.diff(energy, prepend=energy[0]), 0)
    threshold = np.percentile(flux, 97)
    peaks = np.flatnonzero((flux > threshold) & (flux >= np.roll(flux, 1)) & (flux >= np.roll(flux, -1)))
    kept = []
    for peak in peaks:  # one onset per 80 ms, so dense flicker cannot match everything by chance
        if not kept or peak - kept[-1] >= 8:
            kept.append(peak)
    return np.array(kept) * 0.01


def midi_agreement(notes, onsets, tolerance=0.05):
    if not notes or onsets.size == 0:
        return None
    onsets = np.sort(onsets)

    def hit_rate(times):
        idx = np.clip(np.searchsorted(onsets, times), 1, onsets.size - 1)
        nearest = np.minimum(np.abs(onsets[idx] - times), np.abs(onsets[idx - 1] - times))
        return float((nearest <= tolerance).mean())

    times = np.array(notes)
    shifted = [hit_rate(times + s) for s in (-0.73, -0.41, 0.37, 0.69)]
    lags = np.arange(-0.3, 0.301, 0.01)
    rates = [hit_rate(times + lag) for lag in lags]
    return {"notes": len(notes), "withinTolerance": hit_rate(times), "toleranceMs": tolerance * 1000,
            "chanceLevel": float(np.mean(shifted)), "bestLagMs": round(float(lags[int(np.argmax(rates))]) * 1000),
            "atBestLag": float(max(rates))}


def register(song_dir, production, names):
    stem_name = song_dir.name[:-len(" Stems")]
    master_name = ALIASES.get(stem_name, stem_name)
    masters = list(production.rglob(f"{master_name}.wav"))
    if len(masters) != 1:
        return {"song": stem_name, "error": f"{len(masters)} masters named {master_name}.wav"}
    master_path = masters[0]
    master_audio, rate = read(master_path)
    master_probe, factor = probe(master_audio, rate)
    del master_audio
    probe_rate = rate / factor
    stems, total, frames = {}, None, None
    for path in sorted(song_dir.glob("*.wav")):
        role = path.stem[len(stem_name):].strip(" ()") or path.stem
        audio, stem_rate = read(path)
        frames = round(audio.shape[1] * rate / stem_rate) if frames is None else frames  # in master samples
        stems[role] = describe(path)
        p, stem_factor = probe(audio, stem_rate)
        if stem_rate != rate:  # analysis copy only: bring the timing probe onto the master's probe rate
            from fractions import Fraction
            ratio = Fraction(rate / factor / (stem_rate / stem_factor)).limit_denominator(1000)
            p = resample_poly(p, ratio.numerator, ratio.denominator)
            stems[role]["analysisResampledFrom"] = stem_rate
        stems[role]["_probe"] = p
        total = p.copy() if total is None else total[:p.size] + p[:total.size]
        del audio
    master_frames = sf.info(str(master_path)).frames
    cut = extra_span(master_probe, total, factor, rate)
    splice = None if cut is None else (cut, frames - master_frames)
    segments = time_map(splice, frames)
    probe_segments = [{k: int(round(v / factor)) for k, v in seg.items()} for seg in segments]
    mapped = to_master(total, probe_segments, master_probe.size)
    raw = total[:master_probe.size] if total.size >= master_probe.size else np.pad(total, (0, master_probe.size - total.size))
    agree_mapped, agree_raw = windowed(master_probe, mapped, probe_rate), windowed(master_probe, raw, probe_rate)

    result = {"song": stem_name, "master": describe(master_path), "stemFrames": frames,
              "extraStemFrames": frames - master_frames,
              "splice": None if splice is None else {"stemStart": int(splice[0]), "length": int(splice[1]),
                                                       "atSeconds": round(splice[0] / rate, 3),
                                                       "lengthMs": round(splice[1] / rate * 1000, 2)},
              "stemToMaster": segments,
              "stemToMasterUnits": "master-rate samples of the stem timeline; seconds = samples / master sampleRate",
              "masterAgreement": {"median": float(np.median(agree_mapped)), "p10": float(np.percentile(agree_mapped, 10)),
                                  "unregisteredMedian": float(np.median(agree_raw)),
                                  "unregisteredP10": float(np.percentile(agree_raw, 10)),
                                  "windows": int(agree_mapped.size)},
              "sources": {}}
    for role, item in stems.items():
        item.pop("_probe", None) if role not in ("Vocals", "Backing Vocals") else None
        result["sources"][role] = {k: v for k, v in item.items() if k != "_probe"}

    lead, backing = stems.get("Vocals", {}).get("_probe"), stems.get("Backing Vocals", {}).get("_probe")
    if lead is not None and backing is not None:
        lead_m, back_m = to_master(lead, probe_segments, master_probe.size), to_master(backing, probe_segments, master_probe.size)
        a, b = active(lead_m, probe_rate), active(back_m, probe_rate)
        both = a & b
        corr = windowed(lead_m, back_m, probe_rate)
        result["vocalOverlap"] = {"leadActive": float(a.mean()), "backingActive": float(b.mean()),
                                  "bothActive": float(both.mean()),
                                  "backingActiveWhileLeadSilent": float((b & ~a).mean()),
                                  "windowCorrelationMedian": float(np.median(corr)) if corr.size else None,
                                  "windowsCorrelatedOver0_5": float((corr > 0.5).mean()) if corr.size else None}
        for role, signal in (("Vocals", lead_m), ("Backing Vocals", back_m)):
            midi = song_dir / f"{stem_name} ({role}).mid"
            if midi.is_file():
                notes = midi_notes(midi)
                onsets = onset_times(signal, probe_rate)
                agreement = midi_agreement(notes, onsets)
                if splice is not None:
                    cut_s, length_s = splice[0] / rate, splice[1] / rate
                    later = [t for t in notes if t > cut_s + length_s]
                    agreement["afterSplice"] = {
                        "notes": len(later),
                        "asMasterClock": (midi_agreement(later, onsets) or {}).get("withinTolerance"),
                        "asStemClock": (midi_agreement([t - length_s for t in later], onsets) or {}).get("withinTolerance")}
                result["sources"][role]["midi"] = {**describe_midi(midi), "agreement": agreement,
                                                   "lastNoteSeconds": round(max(notes), 3) if notes else None}
    return result


def describe_midi(path):
    return {"path": str(path), "sha256": sha256(path)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stems", type=Path, required=True)
    parser.add_argument("--production", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--names", nargs="*")
    args = parser.parse_args()
    folders = sorted(p for p in args.stems.iterdir() if p.is_dir() and p.name.endswith(" Stems"))
    if args.names:
        folders = [p for p in folders if p.name[:-6] in args.names]
    songs = []
    for folder in folders:
        try:
            songs.append(register(folder, args.production, args.names))
        except Exception as exc:  # noqa: BLE001 - recorded per song
            songs.append({"song": folder.name[:-6], "error": repr(exc)})
        s = songs[-1]
        print(f"{s['song']}: splice={s.get('splice')} agree={s.get('masterAgreement', {}).get('median')}",
              file=sys.stderr, flush=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps({"version": 1, "probeRate": PROBE_RATE, "songs": songs}, indent=1))


if __name__ == "__main__":
    main()
