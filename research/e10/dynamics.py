"""Existing HeadMotion path. Control only its clock and amount, never mouth time."""

import json
import numpy as np
from scipy.ndimage import gaussian_filter1d
from face_expression import HeadMotion
from articulation import CASES, D, SR
from visor import draw


def movement(k, t, amount):
    if k == "lab":
        # Scripted musical dynamics control, including introduction and decay.
        envelope = np.interp(
            t, [0, 1.5, 4, 7, 8, 9, 10, 12, 14], [0, 0.05, 0.6, 0.87, 0.3, 0.98, 0.85, 0.25, 0]
        )
        confidence = 0.9 + 0 * t
        clock = t
    else:
        song = json.loads((D / (k + ".structure.json")).read_text())
        beats = np.array([e["time"] for e in song["events"] if e["kind"] == "beat"])
        grid = song["grid"]
        channels = song["channels"]
        energy = np.array(channels["energy"])
        timeline = np.arange(len(energy)) * grid
        tempo = song["tempo"]["local"]
        confidence = np.interp(
            timeline, [r["time"] for r in tempo], [r["confidence"] for r in tempo]
        )
        section = np.ones_like(timeline)
        for s in song["sections"]:
            tags = s["tags"]
            section[(timeline >= s["start"]) & (timeline < s["end"])] = (
                0.65 + 0.45 * s["energy"]
            ) * (1 - 0.55 * max(tags.get("breakdown", 0), tags.get("quiet", 0)))
        power = (
            0.63 * energy
            + 0.18 * np.array(channels["bass"])
            + 0.12 * np.array(channels["drums"])
            + 0.07 * np.array(channels.get("vocalActivity", energy))
        )
        envelope = gaussian_filter1d(
            (power**1.5 * section * (0.5 + confidence)).clip(0.02, 1.1), 0.55 / grid
        )
        envelope = np.interp(t, timeline, envelope)
        confidence = np.interp(t, timeline, gaussian_filter1d(confidence, 0.8 / grid))
        if len(beats) >= 2:
            phase = np.interp(timeline, beats, np.arange(len(beats)))
            clock = np.interp(t, timeline, gaussian_filter1d(phase, 0.1 / grid))
        else:
            clock = t
            confidence *= 0
    # At 60 bpm each second of virtual path time is a beat. This preserves
    # accumulated phase instead of multiplying song time by a moving tempo.
    for beat, c, e in zip(clock, confidence, envelope):
        weight = float(e * amount)
        path = HeadMotion(tempo=60, amount=weight, beat_confidence=0.6 + 1.4 * min(1.0, 2 * c))
        yield *path.at(beat), weight


def animate(name, data, classes, indices, times, cfg):
    k, a, _ = CASES[name]
    motion = movement(k, times + a, 0 if cfg["reduced"] else min(2, max(0, cfg["motion"])))
    z = data["z"]
    level = ((data["level"] + 49) / 31).clip(0, 1)
    confidence = 1 - z[:, 2]
    strength = level * (0.65 + 0.35 * confidence)
    accent = z[:, 0] * (0.8 + 0.2 * z[:, 3]) * (1 - z[:, 5])
    # Short transient pulses have to coincide with actual renewed energy.
    prior = np.interp(data["t"] - 0.045 * SR, data["t"], level)
    attack = np.maximum(accent * (level - prior).clip(0, 1), (level - prior).clip(0, 1) * 0.65)
    request = 0.52 + 0.26 * strength + 0.14 * attack + 0.035 * level * z[:, 5] - 0.04 * z[:, 1]
    # Modulate the local LED layer with the slow pitch contour, never at F0.
    pitch = gaussian_filter1d(np.clip(data["hz"] / 800, 0, 1), 0.065 * SR / data["t"][1])
    request += 0.022 * pitch * z[:, 5]
    request[classes == "pause"] = 0.54
    request[classes == "closure"] = 0.50
    baseline = 0.65
    current = baseline
    ceiling = np.clip(cfg["ceiling"], 0, 0.93)
    result = []
    left = 0
    for j, path in zip(indices, motion):
        target = float(request[left : j + 1].max())
        left = j + 1
        target = min(ceiling, baseline + (target - baseline) * np.clip(cfg["light"], 0, 1.2))
        if cfg["reduced"]:
            target = min(ceiling, baseline)
        current = min(
            ceiling,
            current
            + np.clip((target - current) * (0.71 if target > current else 0.29), -0.06, 0.06),
        )
        result.append((float(current), *path))
    return result


if __name__ == "__main__":
    for name in CASES:
        draw(name, animate)
    draw("lab", animate, dict(reduced=True), output="reduced")
