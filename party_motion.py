"""Beat-clocked artwork motion and compact displacement maps for FFmpeg."""

from __future__ import annotations

import array
from bisect import bisect_right
from dataclasses import dataclass
import math
import random
from statistics import median
import sys


EFFECT_LABELS = {
    "shuffle": "Shuffle",
    "bounce": "Beat bounce",
    "pulse": "Centre pulse",
    "bloom": "Gradient bloom",
    "crest": "Outward crest",
    "roll": "Slow roll",
    "wave": "Travelling wave",
    "stretch": "Edge stretch",
    "vhs": "VHS slip",
}
MOTIONS = tuple(name for name in EFFECT_LABELS if name not in ("shuffle", "vhs"))
BEATS_PER_MOTION = 8
BLEND_BEATS = 2
FRAME_RATE = 60
VHS_SECONDS = 0.37


def _smooth(value):
    t = min(1.0, max(0.0, value))
    return t * t * (3 - 2 * t)


def beat_length(beats, index, max_gap=1.55):
    """Keep the local cadence through an unexpectedly long onset gap."""
    history = beats[max(0, index - 4):index + 1]
    recent = [b - a for a, b in zip(history, history[1:]) if 0.12 <= b - a <= max_gap]
    typical = median(recent) if recent else None
    if index + 1 < len(beats):
        gap = beats[index + 1] - beats[index]
        if 0.12 <= gap <= max_gap and (typical is None or gap <= typical * 1.6):
            return gap
    return typical or 0.5


@dataclass(frozen=True)
class Plan:
    beats: tuple[float, ...]
    vhs: float | None = None
    order: tuple[str, ...] = MOTIONS
    vhs_fallback: float | None = None
    max_gap: float = 1.55

    @classmethod
    def from_audio(cls, strength, beats):
        times = [time for time, _ in strength]
        levels = [value for _, value in strength]

        def level_at(time):
            index = bisect_right(times, time)
            return max(levels[max(0, index - 1):index + 2], default=0.0)

        active = tuple(beat for beat in beats if level_at(beat + 0.09) > 0.16)
        vhs = None
        if len(active) >= 5:
            preferred = min(16, len(active) // 2)
            vhs = next((beat for beat in active[preferred:]
                        if beat + VHS_SECONDS < times[-1] and level_at(beat + 0.09) > 0.42), None)
        fallback = next((beat for beat in active[len(active) // 2:]
                         if beat + VHS_SECONDS < times[-1]), None)
        return cls(active, vhs, vhs_fallback=fallback)

    def select(self, effect, seed, enabled=None, speed=1):
        if effect == "vhs":
            return Plan(self.beats, self.vhs if self.vhs is not None else self.vhs_fallback, ())
        if speed == 0.5:
            beats = self.beats[::2]
        elif speed == 2:
            beats = []
            for index, beat in enumerate(self.beats):
                beats.append(beat)
                if index + 1 < len(self.beats):
                    gap = self.beats[index + 1] - beat
                    if gap <= beat_length(self.beats, index) * 1.05:
                        beats.append(beat + gap / 2)
            beats = tuple(beats)
        else:
            beats = self.beats
        max_gap = 3.10 if speed == 0.5 else 1.55
        if effect in MOTIONS:
            return Plan(beats, None, (effect,), max_gap=max_gap)
        choices = EFFECT_LABELS if enabled is None else enabled
        order = [motion for motion in MOTIONS if motion in choices]
        random.Random(seed).shuffle(order)
        return Plan(beats, self.vhs if "vhs" in choices else None, tuple(order), max_gap=max_gap)

    def used(self, start, duration):
        end = start + duration
        effects = {}
        for index, beat in enumerate(self.beats):
            if not self.order or not start <= beat + beat_length(self.beats, index, self.max_gap) / 2 < end:
                continue
            scene = index // BEATS_PER_MOTION
            effects[self.order[scene % len(self.order)]] = None
        if self.vhs is not None and start <= self.vhs < end:
            effects["vhs"] = None
        return list(effects)

    def mix(self, time):
        """Return the two adjacent effects, blend, beat phase and beat length."""
        index = bisect_right(self.beats, time) - 1
        if index < 0 or not self.order:
            return None
        elapsed = time - self.beats[index]
        # An untracked break can span seconds. Finish the last bounce at the
        # local tempo and let the existing activity fade take it back to rest.
        period = beat_length(self.beats, index, self.max_gap)
        phase = min(1.0, elapsed / period)
        scene, beat = divmod(index, BEATS_PER_MOTION)
        current = self.order[scene % len(self.order)]
        previous = self.order[(scene - 1) % len(self.order)] if scene else current
        return previous, current, _smooth((beat + phase) / BLEND_BEATS), phase, period

    def vhs_phase(self, time):
        elapsed = time - self.vhs if self.vhs is not None else -1
        if not 0 <= elapsed < VHS_SECONDS:
            return 0.0, 0.0
        # A soft catch, then a short tracking slip and a much quicker return.
        envelope = _smooth(elapsed / 0.055) * (1 - _smooth((elapsed - 0.30) / 0.055))
        return elapsed / VHS_SECONDS, envelope


def _effect_weights(name, phase, beat_length, time):
    pulse = math.sin(math.pi * phase) ** 2 if phase < 1 else 0.0
    swing = math.sin(math.tau * phase)
    if name == "bounce":
        tempo_scale = max(0.78, min(1.22, beat_length / 0.5))
        return {"bounce": pulse ** 0.65 * tempo_scale}
    if name == "pulse":
        return {"pulse": pulse}
    if name == "bloom":
        return {"bloom": pulse}
    if name == "crest":
        return {"crest": pulse}
    if name == "roll":
        return {"roll": swing * pulse}
    if name == "wave":
        return {"wave_sin": math.cos(math.tau * time * 0.9) * pulse,
                "wave_cos": -math.sin(math.tau * time * 0.9) * pulse}
    return {"stretch": swing * pulse}


def _weights(plan, time, scale):
    state = plan.mix(time)
    if state is None:
        return {}
    previous, current, blend, phase, period = state
    weights = {}
    for motion, amount in ((previous, 1 - blend), (current, blend)):
        if amount <= 0:
            continue
        for key, value in _effect_weights(motion, phase, period, time).items():
            weights[key] = weights.get(key, 0.0) + amount * value * scale
    return {key: value for key, value in weights.items() if abs(value) > 1e-5}


def _spatial_fields(x, y, short):
    # Broad falloff across the whole picture. A quiet outer area retains
    # some movement, and the centre no longer sits inside a stationary hole.
    radius = math.hypot(x, y) / math.sqrt(2)
    centre = 1 - 0.50 * _smooth(radius)
    rim = 0.52 + 0.48 * _smooth(radius)
    phase = x * 2.8 + y * 1.9
    wave_x = 0.009 * short * rim
    wave_y = 0.021 * short * rim
    return {
        "bounce": (0.0, 0.024 * short * rim),
        "pulse": (-x * 0.026 * short * centre, (0.005 - y * 0.025) * short * centre),
        "bloom": ((0.006 - x * 0.015) * short * centre,
                  (0.014 - y * 0.029) * short * centre),
        "roll": (-y * 0.032 * short * rim, x * 0.028 * short * rim),
        "wave_sin": (math.sin(phase) * wave_x, math.sin(phase) * wave_y),
        "wave_cos": (math.cos(phase) * wave_x, math.cos(phase) * wave_y),
        "stretch": (x * (0.75 + 0.25 * y) * 0.037 * short * rim,
                    -y * (0.75 - 0.25 * x) * 0.025 * short * rim),
    }


@dataclass(frozen=True)
class MotionMap:
    path: str
    columns: int
    rows: int
    step: int
    padding: int

    @property
    def video_size(self):
        return f"{self.columns}x{2 * self.rows}"

    def filters(self, width, height):
        """Upsample a coarse map once per frame and feed the native remapper."""
        pad = self.padding
        source = (f"[motion]format=gbrp,pad={width + 2 * pad}:{height + 2 * pad}:{pad}:{pad},"
                  f"fillborders=left={pad}:right={pad}:top={pad}:bottom={pad}:mode=mirror[overscan]")
        crop = f"crop={width}:{height}:{self.step}:{self.step}"
        scale = f"scale={self.columns * self.step}:{self.rows * self.step}:flags=bilinear"
        return [
            source,
            "[2:v]split[mesh_x][mesh_y]",
            f"[mesh_x]crop={self.columns}:{self.rows}:0:0,{scale},{crop}[xmap]",
            f"[mesh_y]crop={self.columns}:{self.rows}:0:{self.rows},{scale},{crop}[ymap]",
            "[overscan][xmap][ymap]remap[warped]",
        ]


def write_map(path, profile, plan, duration, *, origin=0.0, extreme=False, strength=1.0,
              checkpoint=None):
    """Write two vertically packed 16-bit maps per output frame."""
    width, height = profile["width"], profile["height"]
    short = min(width, height)
    step = max(12, 2 * round(short / 72))
    columns, rows = math.ceil(width / step) + 2, math.ceil(height / step) + 2
    padding = step * (2 + math.ceil(short * 0.10 / step))
    xs = [i * step - step + step // 2 - 1 for i in range(columns)]
    ys = [i * step - step + step // 2 - 1 for i in range(rows)]
    nx = [2 * x / (width - 1) - 1 for x in xs]
    ny = [2 * y / (height - 1) - 1 for y in ys]
    base = ([x + padding for _ in ys for x in xs],
            [y + padding for y in ys for _ in xs])
    fields = {}
    for y in ny:
        for x in nx:
            for name, (dx, dy) in _spatial_fields(x, y, short).items():
                offsets_x, offsets_y = fields.setdefault(name, ([], []))
                offsets_x.append(dx)
                offsets_y.append(dy)
    vhs_edges = [0.12 + 0.88 * min(1.0, abs(x)) ** 1.55 for x in nx]
    points = [(x, y) for y in ny for x in nx]
    crest = ([math.hypot(x, y) / math.sqrt(2) for x, y in points],
             [(-0.034 * x + 0.007) * short for x, _ in points],
             [(-0.028 * y + 0.006) * short for _, y in points])
    intensity = strength * (1.22 if extreme else 1.0)
    frames = max(1, math.ceil(duration * FRAME_RATE))
    with open(path, "wb") as handle:
        _write_frames(handle, frames, base, fields, crest, plan, origin, intensity,
                      ny, vhs_edges, short, checkpoint)
    return MotionMap(str(path), columns, rows, step, padding)


def _vhs_rows(time, plan, ys, short, intensity):
    phase, burst = plan.vhs_phase(time)
    if not burst:
        return []
    centre = -0.64 + 1.25 * phase
    return [
        (math.exp(-((y - centre) / 0.105) ** 2) -
         0.68 * math.exp(-((y - centre + 0.28) / 0.075) ** 2))
        * 0.066 * short * burst * intensity
        for y in ys
    ]


def _write_frames(handle, frames, base, fields, crest, plan, origin, intensity,
                  ys, edges, short, checkpoint):
    try:
        import numpy as np
    except ImportError:
        np = None

    if np is not None:
        base_map = np.asarray(base, dtype=np.float32)
        fields = {name: np.asarray(values, dtype=np.float32) for name, values in fields.items()}
        edge_weights = np.asarray(edges, dtype=np.float32)
        radius, *crest_vector = np.asarray(crest, dtype=np.float32)
        crest_vector = np.asarray(crest_vector)
    identity = _pack_coordinates(*base)

    for frame in range(frames):
        if checkpoint is not None and frame % 12 == 0:
            checkpoint()
        time = origin + frame / FRAME_RATE
        weights = _weights(plan, time, intensity)
        crest_amount = weights.pop("crest", 0)
        front = plan.mix(time)[3] * 1.12 if crest_amount else 0
        rows = _vhs_rows(time, plan, ys, short, intensity)
        if not weights and not rows and not crest_amount:
            handle.write(identity)
        elif np is not None:
            coordinates = base_map.copy()
            for name, weight in weights.items():
                coordinates += fields[name] * weight
            if crest_amount:
                envelope = 0.30 + 0.70 * np.exp(-((radius - front) / 0.32) ** 2)
                coordinates += crest_vector * envelope * crest_amount
            if rows:
                coordinates[0] += (np.asarray(rows, dtype=np.float32)[:, None] * edge_weights).ravel()
            handle.write(np.rint(coordinates).astype("<u2").tobytes())
        else:
            x, y = (list(axis) for axis in base)
            for name, weight in weights.items():
                dx, dy = fields[name]
                x = [value + delta * weight for value, delta in zip(x, dx)]
                y = [value + delta * weight for value, delta in zip(y, dy)]
            if crest_amount:
                radius, dx, dy = crest
                envelope = [crest_amount * (0.30 + 0.70 * math.exp(-((r - front) / 0.32) ** 2))
                            for r in radius]
                x = [value + delta * gain for value, delta, gain in zip(x, dx, envelope)]
                y = [value + delta * gain for value, delta, gain in zip(y, dy, envelope)]
            if rows:
                x = [value + delta for value, delta in zip(x, (row * edge for row in rows for edge in edges))]
            handle.write(_pack_coordinates(x, y))


def _pack_coordinates(xs, ys):
    data = array.array("H", (round(value) for axis in (xs, ys) for value in axis))
    if sys.byteorder != "little":
        data.byteswap()
    return data.tobytes()
