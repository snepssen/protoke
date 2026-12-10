"""Shared audio measurements and lightweight vector equaliser for Protoke."""

from __future__ import annotations

import array
from bisect import bisect_right
import math
import subprocess
import sys
import wave
from dataclasses import dataclass

import lyrics_engine
import party_motion
import video_effects


RATE = 16000
WAVE_FPS = 50
BAND_FPS = 20
BAND_COUNT = 22
FFT_SIZE = 1024
WINDOW = [0.5 - 0.5 * math.cos(math.tau * i / (FFT_SIZE - 1))
          for i in range(FFT_SIZE)]
BIT_ORDER = [int(f"{i:010b}"[::-1], 2) for i in range(FFT_SIZE)]
FFT_STAGES = [
    (width, [complex(math.cos(-math.tau * i / width), math.sin(-math.tau * i / width))
             for i in range(width // 2)])
    for width in (2, 4, 8, 16, 32, 64, 128, 256, 512, FFT_SIZE)
]
BAND_EDGES = [round(65 * (7400 / 65) ** (i / BAND_COUNT) * FFT_SIZE / RATE)
              for i in range(BAND_COUNT + 1)]
BAND_FREQUENCIES = [round(math.sqrt(low * high) * RATE / FFT_SIZE)
                    for low, high in zip(BAND_EDGES, BAND_EDGES[1:])]
PEAK, BASS, VOICE, MELODY, QUIET = range(5)


@dataclass
class Analysis:
    duration: float
    waveform: list
    bands: list
    strength: list
    beats: list
    beat_offset: int = 0
    motion: party_motion.Plan | None = None
    origin: float = 0.0
    vocals: list[int] | None = None

    def preview(self):
        return {"wave": self.waveform, "waveRate": WAVE_FPS,
                "bands": self.bands, "bandRate": BAND_FPS,
                "frequencies": BAND_FREQUENCIES, "vocalBands": self.vocals,
                "energy": [round(value * 100) for _, value in self.strength[::4]],
                "energyRate": BAND_FPS, "beats": self.beats}


def decode_wav(audio, path, ffmpeg):
    result = subprocess.run(
        [ffmpeg, "-y", "-v", "error", "-i", str(audio),
         "-vn", "-ac", "1", "-ar", str(RATE), "-c:a", "pcm_s16le", str(path)],
        capture_output=True, timeout=900)
    if result.returncode:
        raise RuntimeError("Could not decode audio for preview: " +
                           result.stderr.decode(errors="replace")[-350:])


def read_wav(path):
    with wave.open(str(path), "rb") as source:
        samples = array.array("h", source.readframes(source.getnframes()))
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def _spectrum(samples, centre):
    start = centre - FFT_SIZE // 2
    data = [(samples[start + index] * WINDOW[index] if
             0 <= start + index < len(samples) else 0.0)
            for index in BIT_ORDER]
    for width, rotation in FFT_STAGES:
        half = width // 2
        for offset in range(0, FFT_SIZE, width):
            for i, weight in enumerate(rotation):
                left = offset + i
                right = left + half
                value = weight * data[right]
                data[right] = data[left] - value
                data[left] += value
    magnitudes = [abs(value) for value in data[:FFT_SIZE // 2]]
    return [max(magnitudes[low:max(low + 1, high)])
            for low, high in zip(BAND_EDGES, BAND_EDGES[1:])]


def _spectra(samples, hop):
    try:
        import numpy as np
    except ImportError:
        return [_spectrum(samples, centre) for centre in range(0, len(samples), hop)]
    padded = np.pad(np.asarray(samples), (FFT_SIZE // 2, FFT_SIZE // 2))
    frames = np.lib.stride_tricks.sliding_window_view(padded, FFT_SIZE)[0:len(samples):hop]
    magnitudes = []
    for start in range(0, len(frames), 256):
        bins = np.abs(np.fft.rfft(frames[start:start + 256] * WINDOW))
        bands = [bins[:, low:max(low + 1, high)].max(axis=1)
                 for low, high in zip(BAND_EDGES, BAND_EDGES[1:])]
        magnitudes.extend(np.stack(bands, axis=1).tolist())
    return magnitudes


def _normalised_bands(samples):
    return _shape_bands(_spectra(samples, RATE // BAND_FPS))


def _shape_bands(frames):
    if not frames:
        return []
    references = []
    for band in zip(*frames):
        ordered = sorted(band)
        references.append(max(7000, ordered[int(0.94 * (len(ordered) - 1))]))
    previous = [0.0] * BAND_COUNT
    shaped = []
    for frame in frames:
        for index, value in enumerate(frame):
            relative = max(0.0, value / references[index] - 0.025)
            target = min(1.0, relative ** 0.6)
            speed = 0.64 if target > previous[index] else 0.28
            previous[index] += (target - previous[index]) * speed
        shaped.append([round(level * 100) for level in previous])
    return shaped


def _vocal_bands(mix, voice):
    """Mark where the isolated vocal accounts for most of a midrange band."""
    masks = []
    previous = 0
    for index, frame in enumerate(mix):
        stems = voice[index] if index < len(voice) else []
        mask = 0
        for band, (total, vocal) in enumerate(zip(frame, stems)):
            threshold = 0.42 if previous & (1 << band) else 0.59
            if 185 <= BAND_FREQUENCIES[band] <= 4200 and vocal > max(2600, total * threshold):
                mask |= 1 << band
        masks.append(mask)
        previous = mask
    return masks


def analyse(path, *, spectrum=True, party=False, bpm=None, vocal_pcm=None):
    samples = read_wav(path)
    hop = RATE // WAVE_FPS
    peaks = [max(abs(sample) for sample in samples[start:start + hop])
             for start in range(0, len(samples), hop)]
    scale = max(1200, max(peaks, default=0))
    waveform = [round(value / scale * 100) for value in peaks]
    frames = _spectra(samples, RATE // BAND_FPS) if spectrum else []
    bands = _shape_bands(frames)
    voices = (_vocal_bands(frames, _spectra(read_wav(vocal_pcm), RATE // BAND_FPS))
              if spectrum and vocal_pcm else None)
    # Average before reducing the rate to keep bass transients in the envelope.
    step = 5
    strength, beats = video_effects.party_timeline(
        [sum(samples[i:i + step]) / (32768 * step)
         for i in range(0, len(samples), step)], RATE / step, bpm) if (party or spectrum) else ([], [])
    return Analysis(len(samples) / RATE, waveform, bands, strength, beats,
                    motion=party_motion.Plan.from_audio(strength, beats) if party else None,
                    vocals=voices)


def _path(points):
    first, *tail = points
    return (f"m {round(first[0])} {round(first[1])} l " +
            " ".join(f"{round(x)} {round(y)}" for x, y in tail))


def _rectangle(x, y, w, h):
    return _path([(x, y), (x + w, y), (x + w, y + h), (x, y + h)])


def _perimeter(fraction, width, height, inset):
    fraction = (fraction % 1) * 4
    x0, y0, x1, y1 = inset, inset, width - inset, height - inset
    if fraction < 1:
        return x0 + (x1 - x0) * fraction, y0
    if fraction < 2:
        return x1, y0 + (y1 - y0) * (fraction - 1)
    if fraction < 3:
        return x1 - (x1 - x0) * (fraction - 2), y1
    return x0, y1 - (y1 - y0) * (fraction - 3)


def _strand(time, width, height, energy, phase, thickness):
    points = []
    for i in range(13):
        offset = time * 0.19 + phase - i * 0.009
        inset = min(width, height) * (0.044 + 0.014 * math.sin(i * 0.56 + time * 3))
        points.append((_perimeter(offset, width, height, inset),
                       _perimeter(offset, width, height, inset + thickness * energy)))
    return _path([outer for outer, _ in points] + [inner for _, inner in reversed(points)])


def equaliser_palette(settings):
    """Peak, bass, voice, melody and quiet swatches, in that order."""
    accent = settings.get("accent") or "#FFD400"
    active = settings.get("active") or "#FFFFFF"
    inactive = settings.get("inactive") or "#8A99A8"
    swatches = settings.get("effectColors")
    if isinstance(swatches, list) and len(swatches) >= 5:
        roles = [accent, *swatches[1:5]]
    else:
        bass = swatches[2] if isinstance(swatches, list) and len(swatches) >= 3 else "#8DCFFF"
        roles = [accent, bass, active, "#C2A3EC", inactive]
    return ["#" + video_effects._hex(colour) for colour in roles]


def _band_role(index, level, vocal_mask):
    if level >= 94:
        return PEAK
    if level < 23:
        return QUIET
    frequency = BAND_FREQUENCIES[index]
    if frequency < 225:
        return BASS
    if vocal_mask is None:
        return VOICE if 350 <= frequency <= 2800 else MELODY
    return VOICE if vocal_mask & (1 << index) else MELODY


def lyric_windows(words):
    """Merge closely spaced words into phrases, including plain lyric cues."""
    windows = []
    for word in sorted(words, key=lambda item: item["start"]):
        start, end = word["start"], word["end"]
        if end - start < 0.02:
            continue
        if windows and start - windows[-1][1] <= 0.42:
            windows[-1][1] = max(windows[-1][1], end)
        else:
            windows.append([start, end])
    return windows


def _lyric_clearance(windows, starts, time):
    index = bisect_right(starts, time)
    if index and time < windows[index - 1][1]:
        return 0.0
    return min(1.0, (starts[index] - time) / 0.18) if index < len(starts) else 1.0


def _outward_pulse(beats, index, time, energy, windows, starts):
    """Travel from the bass at the centre to the outer bands in one beat."""
    beat = beats[index]
    period = party_motion.beat_length(beats, index)
    progress = (time - beat) / period
    if progress >= 1.0 or not _lyric_clearance(windows, starts, beat):
        return 0.0, 0.0
    clearance = _lyric_clearance(windows, starts, time)
    level = min(1.0, energy * 1.6) * clearance * (1 - 0.52 * progress)
    return progress, level


def write_equaliser(path, analysis, profile, settings, words=(), checkpoint=None):
    width, height = profile["width"], profile["height"]
    layout = settings["waveform"]
    party = settings.get("visualMode") == "party"
    extreme = party and settings.get("extremeMode")
    controls = settings.get("motionControls")
    lights_enabled = party and (controls is None or controls["lights"])
    light_speed = controls["lightsSpeed"] if controls else 1
    light_strength = controls["lightsStrength"] if controls else 1
    colours = [lyrics_engine.hex_to_ass(colour) for colour in equaliser_palette(settings)]
    perimeter = [colours[index] for index in (PEAK, BASS, MELODY)]
    windows = lyric_windows(words)
    starts = [start for start, _ in windows]
    short = min(width, height)
    beat_index = 0
    last_beat = -10.0
    fps = BAND_FPS
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(lyrics_engine.ASS_HEADER.format(
            play_res_x=width, play_res_y=height, font="Arial",
            active_size=18, inactive_size=18, active=colours[0], inactive=colours[0],
            outline_w=0, outline_w_inactive=0))
        for index, levels in enumerate(analysis.bands):
            if checkpoint is not None and index % 12 == 0:
                checkpoint()
            time = index / fps
            end = min((index + 1) / fps, analysis.duration)
            if end - time < 0.01:
                break
            groups = [[] for _ in colours]
            count = len(levels)
            span = (height * 0.76 if layout == "side" else
                    width * (0.43 if layout == "center" else 0.86)) / count
            energy = (analysis.strength[min(index * 4, len(analysis.strength) - 1)][1]
                      if analysis.strength else 0.0)
            while beat_index < len(analysis.beats) and analysis.beats[beat_index] <= time:
                last_beat = analysis.beats[beat_index]
                beat_index += 1
            front, pulse = (_outward_pulse(analysis.beats, beat_index - 1, time, energy, windows, starts)
                            if beat_index and layout == "center" else (0.0, 0.0))
            vocal = analysis.vocals[index] if analysis.vocals is not None and index < len(analysis.vocals) else None
            for band, level in enumerate(levels):
                extra = 40 * pulse * math.exp(-((band / max(1, count - 1) - front) / 0.13) ** 2)
                display = min(100, level + extra)
                if display < 2:
                    continue
                length = display / 100 * short * 0.105
                if layout == "side":
                    rects = [(width * 0.955 - length, height * 0.90 - band * span, length, span * 0.58)]
                elif layout == "center":
                    x = (band + 0.45) * span
                    bar = span * 0.56
                    rects = [(width / 2 + x, height * 0.935 - length, bar, length),
                             (width / 2 - x - bar, height * 0.935 - length, bar, length)]
                else:
                    rects = [(width * 0.07 + band * span, height * 0.935 - length, span * 0.56, length)]
                groups[_band_role(band, level, vocal)].extend(_rectangle(*rect) for rect in rects)

            def event(layer, colour, opacity, drawing):
                if drawing:
                    handle.write(f"Dialogue: {layer},{lyrics_engine._ass_time(time)},"
                                 f"{lyrics_engine._ass_time(end)},Active,,0,0,0,"
                                 f"{{\\an7\\pos(0,0)\\bord0\\shad0\\1c{colour}"
                                 f"\\1a&H{round(255 * (1 - opacity)):02X}&\\p1}}{drawing}\n")

            for role, (colour, shapes) in enumerate(zip(colours, groups)):
                opacity = 0.97 if role == PEAK else 0.52 if role == QUIET else 0.83
                event(1, colour, opacity, " ".join(shapes))
            if lights_enabled and energy * light_strength > 0.025:
                for strand in range(3 if extreme else 2):
                    event(0, perimeter[(index // 10 + strand) % 3],
                          energy * light_strength * (0.72 if extreme else 0.57),
                          _strand(time * light_speed, width, height, energy,
                                  strand / 3, short * 0.027))
                age = (time - last_beat) * light_speed
                if 0 <= age < 0.4:
                    inset = short * (0.025 + age * 0.17)
                    line = short * 0.004
                    event(0, perimeter[beat_index % 3], energy * light_strength * (1 - age / 0.4) * 0.69, " ".join([
                        _rectangle(inset, inset, width - 2 * inset, line),
                        _rectangle(inset, height - inset, width - 2 * inset, line),
                        _rectangle(inset, inset, line, height - 2 * inset),
                        _rectangle(width - inset, inset, line, height - 2 * inset),
                    ]))


def excerpt(analysis, start, length):
    """Use track-wide normalisation for the proof rather than re-scoring a clip."""
    first = round(start * BAND_FPS)
    count = math.ceil(length * BAND_FPS)
    bands = analysis.bands[first:first + count]
    first_level = round(start * 80)
    levels = analysis.strength[first_level:first_level + math.ceil(length * 80)]
    strength = [(index / 80, value) for index, (_, value) in enumerate(levels)]
    beats = [beat - start for beat in analysis.beats if start <= beat < start + length]
    offset = sum(beat < start for beat in analysis.beats)
    vocals = analysis.vocals[first:first + count] if analysis.vocals is not None else None
    return Analysis(length, [], bands, strength, beats, offset,
                    analysis.motion, analysis.origin + start, vocals)
