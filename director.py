"""Automatic creative director: analysis in, a seeded scene plan out, compiled to the composition recipe.

The director sits between analysis and the existing renderer.  It reads the musical structure
(`music_structure`), the acoustic performance timeline (`acoustic_performance`), optional artwork
analysis (`artwork`) and the user's three creative controls, and writes a versioned scene plan
(`protoke.scene-plan/1`).  `compile_plan` turns that plan into layers, curves, signals and routes of
the existing composition recipe v1, so the Metal preview, the Metal export and the portable wgpu
renderer all draw the same choreography.  No renderer changes are needed: artwork masks arrive as
prepared alpha cut-outs and procedural motifs as generated images.

Controls are independent:
  intensity   how much things move: route depth, camera travel, pulse size, particle density
  creativity  how far the source is transformed: motif layers, per-section variation, lyric themes,
              artwork layering and copies
  aesthetic   the visual language: palettes, motifs, motion character, transitions, lyric colours

Selection is deterministic for a seed.  Regenerating draws a new seed and never reruns analysis.
Photosensitivity limits (luminance pulses at most 3 per second, bounded exposure steps) and reduced
motion apply whatever the aesthetic.  Lyric themes are keyword matches, not an understanding of the
text, and are labelled as such in the plan.
"""
from __future__ import annotations

import hashlib
import json
import math
import random
import re
import struct
import zlib
from pathlib import Path

VERSION = 2
SCHEMA = "protoke.scene-plan/1"
INTENSITY = {"low": 0.25, "moderate": 0.6, "high": 1.0, "maximum": 1.4}
CREATIVITY = {"low": 0, "moderate": 1, "high": 2, "maximum": 3}
AESTHETICS = ("simple", "elegant", "lovely", "wild")

PALETTES = {
    "simple": [[(0.07, 0.07, 0.08), (0.20, 0.21, 0.23), (0.95, 0.95, 0.95), (1.0, 0.83, 0.0)],
               [(0.04, 0.06, 0.09), (0.16, 0.20, 0.26), (0.92, 0.94, 0.97), (0.36, 0.74, 1.0)],
               [(0.09, 0.08, 0.07), (0.24, 0.22, 0.20), (0.96, 0.93, 0.88), (0.95, 0.42, 0.30)]],
    "elegant": [[(0.04, 0.05, 0.12), (0.12, 0.10, 0.26), (0.93, 0.86, 0.70), (0.85, 0.68, 0.33)],
                [(0.03, 0.09, 0.08), (0.06, 0.22, 0.20), (0.90, 0.92, 0.86), (0.78, 0.70, 0.46)],
                [(0.10, 0.03, 0.07), (0.28, 0.07, 0.16), (0.96, 0.88, 0.86), (0.86, 0.62, 0.52)]],
    "lovely": [[(0.98, 0.84, 0.88), (0.86, 0.78, 0.96), (1.0, 0.97, 0.94), (1.0, 0.55, 0.69)],
               [(0.84, 0.94, 0.92), (0.99, 0.88, 0.78), (1.0, 0.98, 0.95), (0.98, 0.58, 0.50)],
               [(0.88, 0.86, 1.0), (0.98, 0.86, 0.95), (1.0, 0.99, 1.0), (0.62, 0.52, 0.98)]],
    "wild": [[(0.05, 0.0, 0.10), (0.95, 0.0, 0.55), (0.0, 1.0, 0.85), (1.0, 0.95, 0.0)],
             [(0.0, 0.02, 0.08), (0.10, 0.25, 1.0), (1.0, 0.20, 0.10), (0.65, 1.0, 0.0)],
             [(0.08, 0.0, 0.02), (1.0, 0.30, 0.0), (0.55, 0.0, 1.0), (0.0, 0.95, 1.0)]],
}
MOTIFS = {
    "simple": ["none", "lines", "border-glow", "light-leak"],
    "elegant": ["bokeh", "light-leak", "border-glow", "rays-soft"],
    "lovely": ["orbs", "petals", "bokeh", "waves"],
    "wild": ["rays", "stripes", "zigzag", "rings", "grid-perspective", "shards"],
}
MOTION = {  # camera travel and pulse character per aesthetic
    "simple": {"drift": 0.006, "push": 0.03, "rotate": 0.0, "pulse": 0.6, "hue": 0.0, "distort": 0.0},
    "elegant": {"drift": 0.012, "push": 0.05, "rotate": 0.01, "pulse": 0.7, "hue": 0.0, "distort": 0.15},
    "lovely": {"drift": 0.014, "push": 0.04, "rotate": 0.015, "pulse": 1.0, "hue": 0.15, "distort": 0.1},
    "wild": {"drift": 0.024, "push": 0.09, "rotate": 0.04, "pulse": 1.5, "hue": 0.6, "distort": 1.4},
}
THEMES = {  # keyword -> motif and particle behaviour (keyword matching only)
    "winter": ({"snow", "winter", "ice", "frozen", "cold", "december", "christmas", "frost"}, "orbs", -0.6),
    "fire": ({"fire", "burn", "burning", "flame", "flames", "heat", "boom", "explode", "explosion"}, "rays", 1.2),
    "water": ({"sea", "ocean", "water", "wave", "waves", "rain", "river", "tears", "drown"}, "waves", -0.3),
    "night": ({"night", "star", "stars", "moon", "dark", "midnight", "sky"}, "bokeh", -0.15),
    "love": ({"love", "heart", "kiss", "darling", "baby", "sweet"}, "orbs", 0.4),
    "city": ({"city", "street", "streets", "lights", "neon", "traffic", "office", "work"}, "grid-perspective", 0.0),
}
ROLE_DEPTH = {"intro": 0.35, "quiet": 0.25, "flow": 0.55, "build": 0.7, "drop": 1.0, "peak": 0.9,
              "breakdown": 0.3, "outro": 0.3, "instrumental": 0.6}


def role_of(section):
    tags = section.get("tags", {})
    for role in ("drop", "peak", "build", "breakdown", "intro", "outro", "quiet", "instrumental"):
        if role in tags:
            return role
    return "flow"


def lyric_themes(words):
    text = {re.sub(r"[^a-z]", "", w.get("text", "").lower()) for w in words or ()}
    found = []
    for name, (keys, motif, fall) in THEMES.items():
        hits = sorted(text & keys)
        if hits:
            found.append({"theme": name, "motif": motif, "fall": fall, "matched": hits[:6],
                          "method": "keyword match"})
    return found


def plan(structure, *, intensity="moderate", creativity="moderate", aesthetic="elegant", seed=1,
         words=(), acoustic=None, artwork=None, has_artwork=True, reduced_motion=False,
         photosensitive_safe=True, width=1920, height=1080):
    """A complete, reproducible scene plan for the whole song."""
    if aesthetic not in AESTHETICS:
        aesthetic = "elegant"
    level, depth = CREATIVITY.get(creativity, 1), INTENSITY.get(intensity, 0.6)
    rng = random.Random(f"{seed}:{aesthetic}:{creativity}")
    base = rng.randrange(len(PALETTES[aesthetic]))
    themes = lyric_themes(words) if level >= 2 else []
    motifs = list(MOTIFS[aesthetic])
    if themes and level >= 2:
        motifs = [t["motif"] for t in themes] + motifs
    labels = []
    for s in structure["sections"]:
        if s["label"] not in labels:
            labels.append(s["label"])
    by_label = {}
    for k, label in enumerate(labels):
        if level == 0:
            motif = "none"
        else:
            pool = motifs if level >= 2 else motifs[:2]
            motif = pool[rng.randrange(len(pool))] if level >= 2 else pool[k % len(pool)]
        by_label[label] = {"motif": motif,
                           "palette": base if level <= 1 else (base + rng.randrange(len(PALETTES[aesthetic]))) % len(PALETTES[aesthetic])}
    bpm = (structure.get("tempo") or {}).get("bpm") or 120
    subject = bool(artwork and artwork.get("subject"))
    scenes = []
    previous = None
    for i, s in enumerate(structure["sections"]):
        role = role_of(s)
        look = dict(by_label[s["label"]])
        if level >= 3 and s.get("repeats") is not None:
            look["variant"] = sum(1 for q in structure["sections"][:i] if q["label"] == s["label"])
        energy = s.get("energy", 0.5)
        camera = {"drop": "push", "peak": "orbit", "build": "creep", "breakdown": "float", "quiet": "still",
                  "intro": "float", "outro": "pull", "instrumental": "orbit"}.get(role, "drift")
        if reduced_motion:
            camera = "still"
        transition = "cut" if role in ("drop",) and depth >= 1.0 and not reduced_motion else (
            "dip" if role in ("drop", "breakdown") else "fade")
        if aesthetic == "elegant" and transition == "cut":
            transition = "dip"
        scenes.append({
            "index": i, "start": s["start"], "end": s["end"], "label": s["label"], "role": role,
            "energy": energy, "depth": round(min(1.0, ROLE_DEPTH[role] * (0.6 + 0.6 * energy)), 3),
            **look, "camera": camera, "transition": {"kind": transition,
                                                     "seconds": 0.0 if transition == "cut" else 0.35 if role == "drop" else 1.2},
            "particles": round((0.15 if role in ("quiet", "intro", "outro", "breakdown") else 0.5 + 0.5 * energy)
                               * (0.6 + 0.4 * level / 3), 3),
            "rim": subject, "typography": {"pitchFollow": role not in ("drop",) or depth < 1.0,
                                            "emphasis": round(0.3 + 0.7 * energy, 2)},
            "repeats": s.get("repeats"),
        })
        previous = role
    palette = PALETTES[aesthetic][base]
    accent = palette[3]
    hexed = lambda c: "#%02X%02X%02X" % tuple(int(255 * v) for v in c)
    return {
        "schema": SCHEMA, "version": VERSION, "seed": int(seed),
        "controls": {"intensity": intensity, "creativity": creativity, "aesthetic": aesthetic,
                     "reducedMotion": bool(reduced_motion), "photosensitiveSafe": bool(photosensitive_safe)},
        "format": {"width": width, "height": height},
        "tempo": bpm, "background": "artwork" if has_artwork else "procedural",
        "subject": subject, "themes": themes, "palette": [list(c) for c in palette],
        "typography": {"accent": hexed(accent), "active": hexed(palette[2] if aesthetic != "lovely" else (1, 1, 1)),
                       "inactive": hexed(tuple(0.55 * a + 0.45 * b for a, b in zip(palette[1], palette[2])))},
        "limits": {"maxLuminancePulsesPerSecond": 3.0, "maxExposureStep": 0.12 if photosensitive_safe else 0.25,
                   "cameraTravel": 0.0 if reduced_motion else round(MOTION[aesthetic]["drift"] * (0.5 + depth), 4)},
        "acoustic": bool(acoustic), "scenes": scenes,
        "inputs": {"structure": structure.get("provenance"), "sections": len(scenes)},
    }


# ----------------------------------------------------------------------------------------------- images

def _png(path, rgba):
    import numpy as np
    h, w, _ = rgba.shape
    data = np.clip(rgba * 255 + 0.5, 0, 255).astype(np.uint8)
    raw = b"".join(b"\x00" + data[y].tobytes() for y in range(h))

    def chunk(tag, body):
        return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body) & 0xFFFFFFFF)
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))
    tmp = Path(str(path) + ".tmp")
    tmp.write_bytes(png)
    tmp.replace(path)


SPINNING = {"rings", "arcs", "rays", "rays-soft", "orbs", "petals", "shards"}


def _grid(w, h, unit=None):
    """Pixel grid centred on the image, in units of `unit` pixels (the frame height by default)."""
    import numpy as np
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    unit = unit or h
    return (x - w / 2) / unit, (y - h / 2) / unit


def backdrop(palette, seed, w, h):
    """Layered gradient with soft light pools and fine grain."""
    import numpy as np
    rng = np.random.default_rng(seed)
    x, y = _grid(w, h)
    a, b = np.array(palette[0]), np.array(palette[1])
    t = np.clip(0.5 + 0.6 * (y * math.cos(seed) + x * math.sin(seed) * 0.4), 0, 1)[..., None]
    img = a * (1 - t) + b * t
    for _ in range(3):
        cx, cy, r = rng.uniform(-0.8, 0.8), rng.uniform(-0.45, 0.45), rng.uniform(0.25, 0.7)
        pool = np.exp(-((x - cx) ** 2 + (y - cy) ** 2) / (2 * r * r))[..., None]
        img = img + pool * 0.18 * (np.array(palette[3]) - img)
    img = img + rng.normal(0, 0.012, (h, w, 1))
    return np.concatenate([np.clip(img, 0, 1), np.ones((h, w, 1))], axis=2)


def motif_image(kind, palette, seed, w, h, unit=None, clear_centre=False):
    """Transparent line or shape motif in the palette's light colours.

    Spinning motifs are drawn on a square canvas as wide as the frame diagonal and faded to nothing
    at its inscribed circle, so no image edge can enter the frame at any rotation."""
    import numpy as np
    rng = np.random.default_rng(seed)
    x, y = _grid(w, h, unit)
    r = np.sqrt(x * x + y * y)
    th = np.arctan2(y, x)
    line = lambda d, width: np.exp(-(d / width) ** 2)
    if kind == "rings":
        a = line(np.abs(((r * 9 + seed % 7 * 0.1) % 1) - 0.5) - 0.0, 0.035) * (r < 0.95)
    elif kind == "arcs":
        a = line((r * 5) % 1 - 0.5, 0.025) * ((np.sin(th * 3 + r * 4 + seed) > 0.2)) * (r < 0.9)
    elif kind in ("rays", "rays-soft"):
        n = 16 if kind == "rays" else 9
        a = np.clip(np.cos(th * n + seed) * 1.2 - 0.6, 0, 1) * np.clip(1.1 - r, 0, 1)
        a = a * (0.55 if kind == "rays-soft" else 1)
    elif kind == "stripes":
        a = line(((x * math.cos(0.6) + y * math.sin(0.6)) * 7) % 1 - 0.5, 0.12)
    elif kind == "zigzag":
        a = line(((y + 0.07 * np.abs(((x * 6) % 1) - 0.5)) * 8) % 1 - 0.5, 0.06)
    elif kind == "grid":
        a = np.maximum(line((x * 8) % 1 - 0.5, 0.012), line((y * 8) % 1 - 0.5, 0.012)) * 0.6
    elif kind == "grid-perspective":
        horizon = -0.05
        below = y > horizon
        depth = 0.25 / np.maximum(y - horizon, 1e-3)
        a = below * np.maximum(line((depth * 2) % 1 - 0.5, 0.05), line(((x * depth) * 2) % 1 - 0.5, 0.05)) \
            * np.clip((y - horizon) * 3, 0, 1)
    elif kind == "lines":
        a = line((y * 3 + 0.5) % 1 - 0.5, 0.004) * 0.7
    elif kind in ("frame", "border-glow"):
        # light at the very edge of the picture, as if the screen itself glowed
        e = np.maximum(np.minimum(w / (unit or h) / 2 - np.abs(x), h / (unit or h) / 2 - np.abs(y)), 0)
        a = 0.9 * np.exp(-e / 0.012) + 0.35 * np.exp(-e / 0.06)
    elif kind == "bokeh":
        # out-of-focus lights, kept towards the edges and corners
        a = np.zeros_like(x)
        for _ in range(26):
            cx, cy = rng.uniform(-0.9, 0.9) * w / (unit or h) / 2 * 1.05, rng.uniform(-0.5, 0.5)
            s = rng.uniform(0.02, 0.07)
            d = np.sqrt((x - cx) ** 2 + (y - cy) ** 2) / s
            disc = np.clip((1.0 - d) * 6, 0, 1) * (0.55 + 0.45 * np.clip(d * 1.2, 0, 1))
            a = np.maximum(a, disc * rng.uniform(0.25, 0.6))
    elif kind == "light-leak":
        # broad warm light spilling in from one or two corners
        a = np.zeros_like(x)
        half = w / (unit or h) / 2
        for _ in range(2):
            cx, cy = rng.choice([-1, 1]) * half * 1.05, rng.choice([-1, 1]) * 0.55
            s = rng.uniform(0.35, 0.6)
            a = np.maximum(a, np.exp(-((x - cx) ** 2 + (y - cy) ** 2) / (2 * s * s)) * rng.uniform(0.35, 0.55))
    elif kind == "orbs":
        a = np.zeros_like(x)
        for _ in range(14):
            cx, cy, s = rng.uniform(-0.9, 0.9), rng.uniform(-0.5, 0.5), rng.uniform(0.03, 0.12)
            a = np.maximum(a, np.exp(-((x - cx) ** 2 + (y - cy) ** 2) / (2 * s * s)) * rng.uniform(0.4, 0.9))
    elif kind == "petals":
        a = np.zeros_like(x)
        for _ in range(18):
            cx, cy, s, ang = rng.uniform(-0.9, 0.9), rng.uniform(-0.5, 0.5), rng.uniform(0.02, 0.05), rng.uniform(0, 6.3)
            u = (x - cx) * math.cos(ang) + (y - cy) * math.sin(ang)
            v = -(x - cx) * math.sin(ang) + (y - cy) * math.cos(ang)
            a = np.maximum(a, np.clip(1 - (u / (2 * s)) ** 2 - (v / s) ** 2, 0, 1) * 0.8)
    elif kind == "waves":
        a = np.zeros_like(x)
        for k in range(5):
            a = np.maximum(a, line(y - 0.25 + k * 0.09 - 0.03 * np.sin(x * (5 + k) + seed + k), 0.006))
    elif kind == "shards":
        a = np.zeros_like(x)
        for _ in range(9):
            ang = rng.uniform(0, 6.3)
            d = x * math.cos(ang) + y * math.sin(ang) - rng.uniform(-0.4, 0.4)
            a = np.maximum(a, line(d, 0.004) * (np.abs(x * -math.sin(ang) + y * math.cos(ang)) < rng.uniform(0.1, 0.5)))
    else:
        a = np.zeros_like(x)
    if clear_centre and kind not in ("frame", "border-glow"):
        # over supplied artwork the middle belongs to the picture's subject and the lyrics
        half = w / (unit or h) / 2
        e = np.sqrt((x / max(half, 1e-3)) ** 2 + (y / 0.5) ** 2)
        a = a * np.clip((e - 0.6) / 0.35, 0, 1)
    if kind in SPINNING and w == h:
        radius = w / 2 / (unit or h)
        a = a * np.clip((radius - r) / (0.12 * radius), 0, 1)
    colour = np.array(palette[3]) * 0.6 + np.array(palette[2]) * 0.4
    rgb = np.broadcast_to(colour, (h, w, 3))
    return np.concatenate([rgb, np.clip(a, 0, 1)[..., None]], axis=2)


def glyph_image(palette, w, h):
    """Abstract voice glyph for vocal sound without words: concentric broken arcs, no letters."""
    import numpy as np
    x, y = _grid(w, h)
    r = np.sqrt(x * x + y * y)
    th = np.arctan2(y, x)
    a = np.zeros_like(x)
    for k, rad in enumerate((0.08, 0.14, 0.21)):
        a = np.maximum(a, np.exp(-((r - rad) / 0.008) ** 2) * (np.cos(th * (3 + k) + k) > -0.2))
    a = np.maximum(a, np.exp(-(r / 0.03) ** 2))
    colour = np.array(palette[3])
    return np.concatenate([np.broadcast_to(colour, (h, w, 3)), a[..., None]], axis=2)


def asset(cache, name, key, make):
    path = Path(cache) / f"{name}-{hashlib.sha256(json.dumps(key).encode()).hexdigest()[:20]}.png"
    if not path.is_file():
        path.parent.mkdir(parents=True, exist_ok=True)
        _png(path, make())
    return str(path)


# ----------------------------------------------------------------------------------------------- signals

def _simplify(times, values, tol=0.01):
    """Piecewise-linear point list in composition microseconds, dropping redundant points."""
    pts = [(int(round(t * 1e6)), float(v)) for t, v in zip(times, values)]
    if len(pts) <= 2:
        return [{"time": t, "value": round(v, 4)} for t, v in pts]
    keep = [pts[0]]
    anchor = 0
    for i in range(2, len(pts)):
        t0, v0 = pts[anchor]
        t1, v1 = pts[i]
        ok = True
        for j in range(anchor + 1, i):
            tj, vj = pts[j]
            if abs(v0 + (v1 - v0) * (tj - t0) / (t1 - t0) - vj) > tol:
                ok = False
                break
        if not ok:
            keep.append(pts[i - 1])
            anchor = i - 1
    keep.append(pts[-1])
    out = []
    for t, v in keep:
        if not out or t > out[-1]["time"]:
            out.append({"time": t, "value": round(max(-64, min(64, v)), 4)})
    return out


def _scene_curve(scenes, value_of, duration, fade_default=0.8):
    """Step-wise scene values with linear transitions at the scene starts (microsecond curve points)."""
    pts = []
    for k, s in enumerate(scenes):
        v = float(value_of(s))
        fade = s["transition"]["seconds"] if k else 0
        t0 = s["start"]
        if k and fade > 0:
            pts.append((max(t0 - fade / 2, pts[-1][0] + 1e-3 if pts else 0), pts[-1][1] if pts else v))
            pts.append((t0 + fade / 2, v))
        else:
            if pts:
                pts.append((max(t0 - 1e-3, pts[-1][0] + 1e-4), pts[-1][1]))
            pts.append((t0, v))
    pts.append((duration, pts[-1][1] if pts else 0))
    out = []
    for t, v in pts:
        us = int(round(max(0.0, t) * 1e6))
        if not out or us > out[-1]["time"]:
            out.append({"time": us, "value": round(v, 4)})
    return out


def _camera(scenes, duration, travel, push, rotate, step=0.25, base=1.06, aspect=16 / 9):
    """Per-scene camera motion sampled into x, y, scale and rotation curves."""
    xs, ys, ss, rs, ts = [], [], [], [], []
    t = 0.0
    k = 0
    while t <= duration:
        while k + 1 < len(scenes) and t >= scenes[k + 1]["start"]:
            k += 1
        s = scenes[k]
        u = (t - s["start"]) / max(1e-3, s["end"] - s["start"])
        mode = s["camera"]
        ph = s["index"] * 1.7
        x = y = rot = 0.0
        sc = base
        if mode == "drift":
            x, y = travel * math.sin(t / 7 + ph), travel * 0.6 * math.cos(t / 9 + ph)
        elif mode == "push":
            sc += push * min(1, u * 1.5)
            x = travel * 0.4 * math.sin(t / 5 + ph)
        elif mode == "creep":
            sc += push * 0.8 * u ** 2
        elif mode == "orbit":
            x, y = travel * math.cos(t / 4 + ph), travel * 0.7 * math.sin(t / 4 + ph)
            rot = rotate * math.sin(t / 6 + ph)
        elif mode == "float":
            y = travel * 0.8 * math.sin(t / 6 + ph)
        elif mode == "pull":
            sc += push * 0.6 * (1 - u)
        ts.append(t)
        xs.append(x)
        ys.append(y)
        ss.append(sc)
        rs.append(rot)
        t += step
    # smooth scene changes in camera mode (0.6 s moving average) so there is no jump at boundaries
    def smooth(v, n=3):
        return [sum(v[max(0, i - n):i + n + 1]) / len(v[max(0, i - n):i + n + 1]) for i in range(len(v))]
    xs, ys, ss, rs = smooth(xs), smooth(ys), smooth(ss), smooth(rs)
    # never reveal the frame edge: zoom enough to cover the rotated, offset frame (long side of 16:9 or 9:16)
    ss = [max(sc, abs(math.cos(r)) + aspect * abs(math.sin(r)) + 2 * max(abs(x), abs(y)) + 0.003)
          for sc, r, x, y in zip(ss, rs, xs, ys)]
    return {"x": _simplify(ts, xs, 0.0005), "y": _simplify(ts, ys, 0.0005),
            "scale": _simplify(ts, ss, 0.0005), "rotation": _simplify(ts, rs, 0.0005)}


def compile_plan(p, structure, *, cover=None, lyrics=None, face=None, equaliser=None, artwork=None,
                 acoustic=None, cache, duration):
    """(layers, signals) of composition recipe v1 for the plan. Deterministic for plan + analysis."""
    import numpy as np
    W, H = 1920, 1080
    if p["format"]["height"] > p["format"]["width"]:
        W, H = 1080, 1920
    ctl = p["controls"]
    depth = INTENSITY[ctl["intensity"]] * (0.3 if ctl["reducedMotion"] else 1)
    level = CREATIVITY[ctl["creativity"]]
    motion = MOTION[ctl["aesthetic"]]
    palettes = PALETTES[ctl["aesthetic"]]
    scenes = p["scenes"]
    grid = structure["grid"]
    ch = {k: np.asarray(v, dtype=float) for k, v in structure["channels"].items()}
    g = np.arange(len(ch["energy"])) * grid
    scene_depth = np.zeros(len(g))
    for s in scenes:
        scene_depth[(g >= s["start"]) & (g < s["end"])] = s["depth"]
    k = max(1, int(1.0 / grid))
    scene_depth = np.convolve(np.pad(scene_depth, k, mode="edge"), np.ones(2 * k + 1) / (2 * k + 1), mode="same")[k:-k]
    signals = []

    def signal(name, values, tol=0.01):
        signals.append({"id": name, "stem": "master", "feature": name, "values": _simplify(g, values, tol)})
        return name

    # luminance pulses: downbeats, or beats when they are slower than the 3 Hz limit
    bpm = p.get("tempo") or 120
    pulse = ch["beatPulse"] if bpm / 60 <= p["limits"]["maxLuminancePulsesPerSecond"] / 1 and ctl["aesthetic"] == "wild" \
        else ch["downbeatPulse"]
    s_bass = signal("drive.bass", ch["bass"] * scene_depth)
    s_drums = signal("drive.drums", ch["drums"] * scene_depth)
    s_energy = signal("drive.energy", ch["energy"])
    s_pulse = signal("drive.pulse", pulse * scene_depth, 0.02)
    s_beat = signal("drive.beat", ch["beatPulse"] * scene_depth, 0.02)
    s_bright = signal("drive.brightness", ch["brightness"] * scene_depth)
    s_tension = signal("drive.tension", ch["tension"])
    layers = []
    travel = p["limits"]["cameraTravel"]
    # supplied artwork is composed by its author: zoom in less so titles and edges stay in frame
    framed = p["background"] == "artwork"
    cam = _camera(scenes, duration, travel * (0.6 if framed else 1),
                  motion["push"] * (0.5 + depth) * (0 if ctl["reducedMotion"] else 1) * (0.4 if framed else 1),
                  motion["rotate"] * depth * (0.5 if framed else 1), base=1.025 if framed else 1.06,
                  aspect=max(W, H) / min(W, H))
    exposure_amt = min(p["limits"]["maxExposureStep"], 0.08 * depth * motion["pulse"])
    bg_routes = [{"signal": s_pulse, "parameter": "exposure", "combine": "add", "amount": round(exposure_amt, 4)},
                 {"signal": s_energy, "parameter": "light", "combine": "add", "amount": round(0.12 * depth, 4)},
                 {"signal": s_tension, "parameter": "scale", "combine": "add", "amount": round(0.04 * depth, 4)}]
    cut_out = bool(artwork and artwork.get("subject") and p["background"] == "artwork")
    if motion["distort"] and not cut_out:  # a distorted plate would no longer line up with the cut-out
        bg_routes.append({"signal": s_bass, "parameter": "distortion", "combine": "add",
                          "amount": round(motion["distort"] * depth, 4)})
    accent = list(palettes[0][3]) if not p.get("palette") else list(p["palette"][3])
    background = (artwork or {}).get("background") or cover
    if p["background"] == "artwork" and background:
        layers.append({"kind": "image", "asset": background, "curves": cam, "routes": bg_routes,
                       "values": {"vignette": 0.18}, "lightColor": accent})
    else:
        # procedural: one backdrop per repetition label, crossfaded by scene
        used = []
        for s in scenes:
            if (s["label"], s["palette"]) not in used:
                used.append((s["label"], s["palette"]))
        used = used[:10]
        for n, (label, pal) in enumerate(used):
            path = asset(cache, "backdrop", [VERSION, palettes[pal], p["seed"], label, W, H],
                         lambda: backdrop(palettes[pal], p["seed"] * 31 + n, W, H))
            opacity = _scene_curve(scenes, lambda s: 1.0 if (s["label"], s["palette"]) == (label, pal) or (
                n == 0 and (s["label"], s["palette"]) not in used) else 0.0, duration)
            layers.append({"kind": "image", "asset": path, "curves": {**cam, "opacity": opacity},
                           "routes": bg_routes, "values": {"vignette": 0.22}, "lightColor": accent})
    # motif layers (creativity >= 1), one per distinct motif, faded in for their scenes
    if level >= 1:
        motifs = []
        for s in scenes:
            if s["motif"] != "none" and (s["motif"], s["palette"]) not in motifs:
                motifs.append((s["motif"], s["palette"]))
        D = int(math.ceil(math.hypot(W, H) / 2)) * 2
        for n, (motif, pal) in enumerate(motifs[:6 if level >= 2 else 2]):
            spins = motif in SPINNING
            size = (D, D) if spins else (W, H)
            clear = p["background"] == "artwork"
            path = asset(cache, "motif", [VERSION, 3, motif, palettes[pal], p["seed"], size, H, clear],
                         lambda: motif_image(motif, palettes[pal], p["seed"] + n, *size, unit=H, clear_centre=clear))
            strength = 0.35 + 0.15 * level
            opacity = _scene_curve(scenes, lambda s: strength * (0.5 + 0.5 * s["depth"])
                                   if (s["motif"], s["palette"]) == (motif, pal) else 0.0, duration)
            spin = [{"time": 0, "value": 0.0},
                    {"time": int(duration * 1e6), "value": round((0.002 if ctl["reducedMotion"] else 0.012)
                                                                  * duration * (1 if n % 2 else -1) * (0.4 + depth), 4)}]
            layer = {"kind": "image", "asset": path, "curves": {"opacity": opacity}, "values": {"scale": 1.0}}
            routes = [{"signal": s_bass, "parameter": "glow", "combine": "add", "amount": round(0.6 * depth, 4)}]
            if spins:
                layer["curves"]["rotation"] = spin
                layer["rect"] = [round((1 - D / W) / 2, 5), round((1 - D / H) / 2, 5), round(D / W, 5), round(D / H, 5)]
                routes.append({"signal": s_beat, "parameter": "scale", "combine": "add",
                               "amount": round(0.035 * depth * motion["pulse"], 4)})
            else:
                # frame-aligned motifs stay put and breathe in brightness, so edges never move inwards
                routes.append({"signal": s_beat, "parameter": "opacity", "combine": "add",
                               "amount": round(0.18 * depth * motion["pulse"], 4)})
            layers.append({**layer, "routes": routes})
    # foreground subject cut-out with parallax and rim light sectors that act as a spatial equaliser
    if artwork and artwork.get("subject") and p["background"] == "artwork":
        # the cut-out follows the background exactly (same zoom, tilt, light and pulses) and moves only a
        # little further for depth, never more than the plate's filled margin hides
        lead = 1.0 if ctl["reducedMotion"] else 1.2
        par = {key: ([{"time": q["time"], "value": round(q["value"] * lead, 5)} for q in pts] if key in ("x", "y")
                     else pts) for key, pts in cam.items()}
        layers.append({"kind": "image", "asset": artwork["subject"], "curves": par, "routes": bg_routes,
                       "values": {"vignette": 0.18}, "lightColor": accent})
        sectors = artwork.get("rim") or []
        sources = []
        for n, sector in enumerate(sectors):
            channel = ("bass", "drums", "brightness", "vocalActivity", "bass", "drums")[n % 6]
            base = ch.get(channel, ch["energy"]) * scene_depth
            if "vocalPitch" in ch and "vocalActivity" in ch and sectors:
                # pitch moves a light spot around the outline: sector n lights when pitch maps to its angle
                pos = (ch["vocalPitch"] + 1) / 2 * (len(sectors) - 1)
                spot = np.exp(-((pos - n) ** 2) / 0.8) * ch["vocalActivity"]
                base = np.maximum(base * 0.8, spot)
            name = signal(f"rim.{n}", np.clip(base, 0, 1))
            sources.append(channel)
            colour = list(palettes[(scenes[0]["palette"] + n) % len(palettes)][3 if n % 2 == 0 else 2])
            layers.append({"kind": "image", "asset": sector, "color": colour + [1.0], "curves": par,
                           "values": {"opacity": 0.0, "glow": 0.4},
                           "routes": [{"signal": name, "parameter": "opacity", "combine": "add",
                                       "amount": round(min(1.0, 0.55 + 0.4 * depth), 4)}]})
    # particles
    fall = next((t["fall"] for t in p.get("themes", [])), {"simple": 0.0, "elegant": -0.4, "lovely": -0.25,
                                                           "wild": 1.0}[ctl["aesthetic"]])
    emission = _scene_curve(scenes, lambda s: s["particles"] * (0.4 + 0.6 * depth), duration)
    layers.append({"kind": "particles", "color": [*p["palette"][2], 0.42],
                   "curves": {"emission": emission},
                   "values": {"fall": 0.0 if ctl["reducedMotion"] else fall},
                   "routes": [{"signal": s_drums, "parameter": "emission", "combine": "add", "amount": round(0.5 * depth, 4)}]})
    # wordless vocal sound: an abstract glyph, never text
    if acoustic and "unlabelledVocal" in ch:
        voc = ch["unlabelledVocal"] * np.clip(ch.get("vocalActivity", ch["unlabelledVocal"]), 0, 1)
        name = signal("vocal.unlabelled", voc)
        path = asset(cache, "glyph", [VERSION, p["palette"], W, H], lambda: glyph_image(p["palette"], W, H))
        layers.append({"kind": "image", "asset": path, "rect": [0.3, 0.32, 0.4, 0.4],
                       "values": {"opacity": 0.0, "glow": 0.8},
                       "routes": [{"signal": name, "parameter": "opacity", "combine": "add", "amount": 0.85},
                                  {"signal": s_beat, "parameter": "scale", "combine": "add",
                                   "amount": round(0.08 * depth, 4)}]})
    for kind, path in (("waveform", equaliser), ("visor", face)):
        if path:
            layers.append({"kind": kind, "asset": str(Path(path).resolve())})
    if lyrics:
        text_routes = [{"signal": s_energy, "parameter": "glow", "combine": "add", "amount": round(0.35 * depth, 4)}]
        if "vocalPitch" in ch and not ctl["reducedMotion"]:
            pitch = signal("vocal.pitch", ch["vocalPitch"] * np.where(scene_depth > 0, 1, 0), 0.01)
            # relative movement of the stable lyric layout: up for higher notes, at most ~2.5% of the height
            text_routes.append({"signal": pitch, "parameter": "y", "combine": "add",
                                "amount": round(-0.025 * min(1.0, depth + 0.2), 4)})
        layers.append({"kind": "text", "asset": str(Path(lyrics).resolve()), "routes": text_routes})
    return layers, signals


def summary(p):
    roles = {}
    for s in p["scenes"]:
        roles[s["role"]] = roles.get(s["role"], 0) + 1
    return (f"{len(p['scenes'])} scenes ({', '.join(f'{v} {k}' for k, v in sorted(roles.items()))}); "
            f"{p['controls']['aesthetic']}, intensity {p['controls']['intensity']}, creativity {p['controls']['creativity']}, "
            f"seed {p['seed']}" + (f"; lyric themes: {', '.join(t['theme'] for t in p['themes'])} (keyword match)"
                                   if p.get("themes") else ""))
