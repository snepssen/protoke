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
import tempfile
import zlib
from pathlib import Path

VERSION = 3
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
    timed = [w for w in words if isinstance(w.get("start"), (int, float)) and isinstance(w.get("end"), (int, float))]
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
        onsets = [w for w in timed if s["start"] <= w["start"] < s["end"]]
        rapid = len(onsets) / max(s["end"] - s["start"], 0.001) >= 3.8
        sustained = any(w["end"] - w["start"] >= 0.7 for w in onsets)
        scenes.append({
            "index": i, "start": s["start"], "end": s["end"], "label": s["label"], "role": role,
            "energy": energy, "depth": round(min(1.0, ROLE_DEPTH[role] * (0.6 + 0.6 * energy)), 3),
            **look, "camera": camera, "transition": {"kind": transition,
                                                     "seconds": 0.0 if transition == "cut" else 0.35 if role == "drop" else 1.2},
            "particles": round((0.15 if role in ("quiet", "intro", "outro", "breakdown") else 0.5 + 0.5 * energy)
                               * (0.6 + 0.4 * level / 3), 3),
            "rim": subject, "vocalDelivery": "rapid" if rapid else "sustained" if sustained else "ordinary",
            "typography": {"pitchFollow": not rapid and (role != "drop" or depth < 1.0),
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
    with tempfile.NamedTemporaryFile(dir=Path(path).parent, delete=False) as handle:
        tmp = Path(handle.name)
        try:
            handle.write(png)
            handle.close()
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)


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


def soft_light():
    import numpy as np

    y, x = np.mgrid[-1:1:128j, -1:1:128j]
    alpha = np.maximum(0, 1 - x * x - y * y) ** 3
    return np.dstack((np.ones((128, 128, 3)), alpha))


# ----------------------------------------------------------------------------------------------- signals

def _simplify(times, values, tol=0.01):
    """Piecewise-linear point list in composition microseconds, dropping redundant points."""
    pts = [(int(round(t * 1e6)), float(v)) for t, v in zip(times, values)]
    if len(pts) <= 2:
        return [{"time": t, "value": round(v, 4)} for t, v in pts]
    import numpy as np
    # Long spans are checked in one vectorised step with the same arithmetic,
    # in the same order, as the scalar loop (integer microseconds convert to
    # float64 exactly), so the kept points are identical.
    times_us = np.fromiter((t for t, _ in pts), dtype=np.int64, count=len(pts))
    levels = np.fromiter((v for _, v in pts), dtype=np.float64, count=len(pts))
    keep = [pts[0]]
    anchor = 0
    for i in range(2, len(pts)):
        t0, v0 = pts[anchor]
        t1, v1 = pts[i]
        ok = True
        if i - anchor > 24:
            span = slice(anchor + 1, i)
            ok = not (np.abs(v0 + (v1 - v0) * (times_us[span] - t0) / (t1 - t0) - levels[span]) > tol).any()
        else:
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
        if s.get("budget"):
            gain = s["budget"]["camera"]
            x,y,rot,sc = x*gain,y*gain,rot*gain,base+(sc-base)*gain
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


def bounded_pulse(values, grid, frequency, decay):
    """Regenerate an accent envelope with a minimum interval between triggers."""
    import numpy as np
    interval = math.ceil(1/(frequency*grid))
    ramp = np.exp(-np.arange(math.ceil(.55/grid))*grid/decay)
    envelope = np.zeros_like(values)
    last = -interval
    for i in np.flatnonzero(np.diff(values,prepend=0) > .3):
        if i-last >= interval:
            stop = min(i+len(ramp),len(values))
            envelope[i:stop] = np.maximum(envelope[i:stop],ramp[:stop-i]*values[i])
            last = i
    return envelope


def compile_plan(p, structure, *, cover=None, lyrics=None, face=None, equaliser=None, artwork=None,
                 acoustic=None, cache, duration):
    """(layers, signals) of composition recipe v1 for the plan. Deterministic for plan + analysis."""
    import numpy as np
    modern = p.get("schema") == "protoke.scene-plan/2"
    layout = p.get("layout") or {}
    karaoke = bool(layout.get("composition"))
    if p.get("still"):
        layers = stage_layers(layout,cover,artwork)
        layers.extend({"kind":kind,"asset":str(Path(path).resolve())}
                      for kind,path in (("waveform",equaliser),("visor",face),("text",lyrics)) if path)
        return layers,[]
    minimal = karaoke and layout["composition"] == "protogen" and p["controls"]["creativity"] == "low"
    W,H = ((1280,720) if modern else (1920,1080))
    if p["format"]["height"] > p["format"]["width"]:
        W,H = H,W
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

    def smooth(values, seconds=0.15):
        count = max(1, round(seconds / grid))
        return np.convolve(np.pad(values, count, mode="edge"), np.ones(2 * count + 1) / (2 * count + 1), mode="valid")

    # luminance pulses: downbeats, or beats when they are slower than the 3 Hz limit
    bpm = p.get("tempo") or 120
    frequency = p["limits"]["maxLuminancePulsesPerSecond"]
    use_beats = bpm/60 <= frequency and ctl["aesthetic"] == "wild"
    pulse = ch["beatPulse"] if use_beats else ch["downbeatPulse"]
    if modern:
        pulse = bounded_pulse(pulse,grid,frequency,.12 if use_beats else .25)
    s_bass = signal("drive.bass", smooth(ch["bass"]) * scene_depth)
    s_drums = signal("drive.drums", smooth(ch["drums"], 0.07) * scene_depth)
    s_energy = signal("drive.energy", smooth(ch["energy"]))
    s_pulse = signal("drive.pulse", pulse * scene_depth, 0.02)
    s_beat = signal("drive.beat", ch["beatPulse"] * scene_depth, 0.02)
    s_bright = signal("drive.brightness", ch["brightness"] * scene_depth)
    s_tension = signal("drive.tension", ch["tension"])
    s_backing = signal("drive.backing",smooth(ch["backing"],.55)*scene_depth) if modern and "backing" in ch else s_bright
    s_atmosphere = signal("drive.instrument",smooth(ch["instrument"],.65)*scene_depth) if modern and "instrument" in ch else s_energy
    layers = []
    travel = p["limits"]["cameraTravel"]
    # supplied artwork is composed by its author: zoom in less so titles and edges stay in frame
    framed = p["background"] == "artwork"
    protection = (artwork or {}).get("protection", {}) if framed else {}
    stationary = bool(protection) or modern and framed
    static = protection.get("mode") == "static" or modern and ctl.get("artwork") == "static"
    art_rect = [0, 0, 1, 1]
    if stationary and (source := (artwork or {}).get("source")):
        # Contain the authored image for different aspect ratios. The base and
        # restoration layer share the same transform and sample the same pixels.
        ratio = (source["width"] / source["height"]) / (W / H)
        width, height = min(1.0, ratio), min(1.0, 1 / ratio)
        art_rect = [(1 - width) / 2, (1 - height) / 2, width, height]
    if modern and framed:
        frame = layout.get("artFrame") or [0,0,1,1]
        art_rect = frame if karaoke or not (artwork or {}).get("source") else _contain(frame,artwork["source"],W,H)
    cam = _camera(scenes, duration, travel * (0.6 if framed else 1),
                  motion["push"] * (0.5 + depth) * (0 if ctl["reducedMotion"] else 1) * (0.4 if framed else 1),
                  motion["rotate"] * depth * (0.5 if framed else 1), base=1.025 if framed else 1.06,
                  aspect=max(W, H) / min(W, H))
    exposure_amt = min(p["limits"]["maxExposureStep"], 0.08 * depth * motion["pulse"])
    bg_routes = [{"signal": s_pulse, "parameter": "exposure", "combine": "add", "amount": round(exposure_amt, 4)},
                 {"signal": s_energy, "parameter": "light", "combine": "add", "amount": round(0.12 * depth, 4)},
                 {"signal": s_tension, "parameter": "scale", "combine": "add", "amount": round(0.04 * depth, 4)}]
    cut_out = bool(artwork and artwork.get("subject") and p["background"] == "artwork")
    if modern:
        # Camera owns scale. Local texture changes are inhibited while
        # reading or on a protected source, and exposure is the accent.
        bg_routes = [{"signal":s_pulse,"parameter":"exposure","combine":"add","amount":round(exposure_amt*.68,4)},
                     {"signal":s_atmosphere,"parameter":"light","combine":"add","amount":round(.075*depth,4)}]
    if motion["distort"] and not cut_out and not modern:  # a distorted plate would no longer line up with the cut-out
        bg_routes.append({"signal": s_bass, "parameter": "distortion", "combine": "add",
                          "amount": round(motion["distort"] * depth, 4)})
    accent = list(palettes[0][3]) if not p.get("palette") else list(p["palette"][3])
    background = protection.get("plate") or (artwork or {}).get("background") or cover
    if p["background"] == "artwork" and background:
        if stationary:
            if art_rect != [0, 0, 1, 1] and not karaoke:
                if modern:
                    colour = p["palette"][0]
                    source_colours = (artwork or {}).get("palette", [])
                    artwork_colour = source_colours[0]["rgb"] if source_colours else colour
                    base = tuple(round(.031+.20*a+.11*b,4) for a,b in zip(colour,artwork_colour))
                    tone = [base,tuple(.067+.27*v for v in p["palette"][1]),p["palette"][2],p["palette"][3]]
                    surround = asset(cache,"artwork-surround",[1,tone,p["seed"],W,H],
                                     lambda:backdrop(tone,p["seed"],W,H))
                    layers.append({"kind":"image","asset":surround})
                else:
                    layers.append({"kind": "solid", "color": [*p["palette"][0], 1]})
            layers.append({"kind": "image", "asset": background, "rect": art_rect})
            if (modern and not static and ctl["artwork"]=="depth" and not ctl["reducedMotion"]
                    and (safe := protection.get("safeMotion"))):
                # Full source base plus a feathered moving patch. The content
                # outside this mask is the stationary authored artwork.
                phase = (p["seed"]%223)*.071
                gesture = np.asarray([.0]*len(g))
                for scene in scenes:
                    t = (g >= scene["start"]) & (g < scene["end"])
                    gesture[t] = scene["budget"]["camera"]*scene["depth"]
                gesture = smooth(gesture,.65)
                x = .0052*art_rect[2]*min(1,depth)*np.sin(.68*g+phase)*gesture
                y = .0032*art_rect[3]*min(1,depth)*np.sin(.49*g+.6*phase)*gesture
                layers.append({"kind":"image","asset":safe,"rect":art_rect,
                               "curves":{"x":_simplify(g,x,.0003),"y":_simplify(g,y,.0003)}})
        else:
            layers.append({"kind": "image", "asset": background, "curves": cam, "routes": bg_routes,
                           "values": {"vignette": 0.18}, "lightColor": accent})
    elif minimal:
        layers.extend(stage_layers(layout,None,None))
    elif karaoke and layout["composition"] == "protogen":
        # The eyes and mouth hold the contrast. Support them with restrained
        # atmosphere and instrumental light instead of busy line motifs.
        colour = tuple(.018+.15*c for c in p["palette"][0])
        tone = [colour,tuple(.036+.15*c for c in p["palette"][1]),p["palette"][2],
                tuple(.10+.26*c for c in accent)]
        sky = asset(cache,"visor-atmosphere",[1,tone,p["seed"],W,H],lambda:backdrop(tone,p["seed"],W,H))
        layers.append({"kind":"image","asset":sky,"routes":bg_routes,"lightColor":tone[3]})
    else:
        # procedural: one backdrop per repetition label, crossfaded by scene
        used = list(dict.fromkeys((None if modern else s["label"],s["palette"]) for s in scenes))[:10]
        for n,(label,pal) in enumerate(used):
            path = asset(cache,"backdrop",[VERSION,palettes[pal],p["seed"],label,W,H],
                         lambda:backdrop(palettes[pal],p["seed"]*31+n,W,H))
            opacity = _scene_curve(scenes,lambda s:1. if (None if modern else s["label"],s["palette"])==(label,pal)
                                   or (n==0 and (None if modern else s["label"],s["palette"]) not in used) else 0.,duration)
            if modern and n == 0:
                opacity = [{"time":0,"value":1.}]
            layers.append({"kind":"image","asset":path,"curves":{**cam,"opacity":opacity},
                           "routes":bg_routes,"values":{"vignette":.22},"lightColor":accent})
    # motif layers (creativity >= 1), one per distinct motif, faded in for their scenes
    if stationary and not static and level >= 1 and (not modern or artwork and protection.get("overlay")):
        points = artwork.get("lightPoints") or []
        if points and p["seed"] % 2:
            points = points[::-1]
        # Aesthetic changes the footprint, palette and movement of the light
        # around features already present in the cover.
        width_fraction, tint_mix, strength, travel = {
            "simple": (0.18, 0.18, 0.055, 0.0),
            "elegant": (0.24, 0.32, 0.085, 0.003),
            "lovely": (0.43, 0.65, 0.17, 0.008),
            "wild": (0.35, 0.85, 0.21, 0.013),
        }[ctl["aesthetic"]]
        for n, point in enumerate(points[:1 if level == 1 and depth < 1 else 2]):
            x, y, aw, ah = art_rect
            width = width_fraction * aw
            height = width * W / H
            tint_ref = accent if n == 0 else p["palette"][2]
            tint = [round((1 - tint_mix) * c + tint_mix * a, 3) for c, a in zip(point["rgb"], tint_ref)]
            opacity = _scene_curve(scenes, lambda s: s["depth"] * strength * (0.4 + 0.6 * depth), duration)
            rect = [x + point["x"] * aw - width / 2, y + point["y"] * ah - height / 2, width, height]
            light = asset(cache, "soft-light", [1], soft_light)
            curves = {"opacity": opacity}
            if travel and not ctl["reducedMotion"]:
                drift = np.sin(g * 0.45 + n * 2 + p["seed"] % 7) * travel * aw * scene_depth
                curves["x"] = _simplify(g, drift, 0.0007)
            layers.append({"kind": "image", "asset": light, "rect": rect, "color": [*tint, 1], "curves": curves,
                           "routes": [{"signal": s_pulse if n == 0 else s_backing, "parameter": "opacity",
                                       "combine": "add", "amount": min(0.12, strength * 0.5 * depth)}]})
    if level >= 1 and not stationary and not (karaoke and layout["composition"] == "protogen"):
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
            strength = (0.13 + .10 * level) if karaoke else (0.35 + 0.15 * level)
            opacity = _scene_curve(scenes, lambda s: strength * (0.5 + 0.5 * s["depth"])
                                   if (s["motif"], s["palette"]) == (motif, pal) else 0.0, duration)
            spin = [{"time": 0, "value": 0.0},
                    {"time": int(duration * 1e6), "value": round((0.002 if ctl["reducedMotion"] else 0.012)
                                                                  * duration * (1 if n % 2 else -1) * (0.4 + depth), 4)}]
            layer = {"kind": "image", "asset": path, "curves": {"opacity": opacity}, "values": {"scale": 1.0}}
            routes = [{"signal": s_bass, "parameter": "glow", "combine": "add", "amount": round(0.6 * depth, 4)}]
            if spins:
                if not modern or not ctl["reducedMotion"]:
                    layer["curves"]["rotation"] = spin
                layer["rect"] = [round((1 - D / W) / 2, 5), round((1 - D / H) / 2, 5), round(D / W, 5), round(D / H, 5)]
                if not modern or not ctl["reducedMotion"]:
                    routes.append({"signal": s_beat, "parameter": "scale", "combine": "add",
                                   "amount": round(0.035 * depth * motion["pulse"], 4)})
            else:
                # frame-aligned motifs stay put and breathe in brightness, so edges never move inwards
                amount = round(0.18 * depth * motion["pulse"], 4)
                if modern:
                    amount = min(amount,p["limits"]["maxExposureStep"])
                routes.append({"signal": s_pulse if modern else s_beat, "parameter": "opacity", "combine": "add",
                               "amount": amount})
            layers.append({**layer, "routes": routes})
    # foreground subject cut-out with parallax and rim light sectors that act as a spatial equaliser
    if artwork and artwork.get("subject") and p["background"] == "artwork":
        # the cut-out follows the background exactly (same zoom, tilt, light and pulses) and moves only a
        # little further for depth, never more than the plate's filled margin hides
        lead = 1.0 if ctl["reducedMotion"] else 1.2
        par = {key: ([{"time": q["time"], "value": round(q["value"] * lead, 5)} for q in pts] if key in ("x", "y")
                     else pts) for key, pts in cam.items()}
        if stationary:
            par = {}
        else:
            layers.append({"kind": "image", "asset": artwork["subject"], "curves": par, "routes": bg_routes,
                           "values": {"vignette": 0.18}, "lightColor": accent})
        sectors = (artwork.get("rim") or []) if not modern and (not stationary or level > 0) else []
        sources = []
        for n, sector in enumerate(sectors):
            channel = ("bass", "drums", "brightness", "vocalActivity", "bass", "drums")[n % 6]
            base = ch.get(channel, ch["energy"]) * scene_depth
            if "vocalPitch" in ch and "vocalActivity" in ch and sectors:
                # pitch moves a light spot around the outline: sector n lights when pitch maps to its angle
                pos = (ch["vocalPitch"] + 1) / 2 * (len(sectors) - 1)
                spot = np.exp(-((pos - n) ** 2) / 0.8) * ch["vocalActivity"]
                base = np.maximum(base * 0.8, spot)
            name = signal(f"rim.{n}", np.clip(smooth(base), 0, 1))
            sources.append(channel)
            colour = list(palettes[(scenes[0]["palette"] + n) % len(palettes)][3 if n % 2 == 0 else 2])
            rim_strength = {"simple": 0.10, "elegant": 0.23, "lovely": 0.34, "wild": 0.51}[ctl["aesthetic"]]
            layers.append({"kind": "image", "asset": sector, "color": colour + [1.0], "curves": par, "rect": art_rect,
                           "values": {"opacity": 0.0, "glow": 0.4},
                           "routes": [{"signal": name, "parameter": "opacity", "combine": "add",
                                       "amount": round(rim_strength * (0.37 + 0.55 * depth) if stationary else
                                                       min(1.0, 0.55 + 0.4 * depth), 4)}]})
    # particles
    fall = next((t["fall"] for t in p.get("themes", [])), {"simple": 0.0, "elegant": -0.4, "lovely": -0.25,
                                                           "wild": 1.0}[ctl["aesthetic"]])
    emission = _scene_curve(scenes, lambda s: s["particles"] * (0.4 + 0.6 * depth), duration)
    if (level > 0 and not static and not ctl["reducedMotion"] and (not modern or not framed)
            and not (karaoke and layout["composition"] == "protogen" and level < 2)):
        particle_alpha = {"simple": 0.16, "elegant": 0.22, "lovely": 0.36, "wild": 0.52}[ctl["aesthetic"]]
        layers.append({"kind": "particles", "rect": art_rect, "color": [*p["palette"][2], particle_alpha if stationary else 0.42],
                       "curves": {"emission": emission}, "values": {"fall": fall},
                       "routes": [{"signal": s_drums, "parameter": "emission", "combine": "add", "amount": round(0.32 * depth, 4)}]})
    # wordless vocal sound: an abstract glyph, never text
    if acoustic and "unlabelledVocal" in ch and (not modern or level > 0 and not ctl["reducedMotion"] and not framed):
        voc = ch["unlabelledVocal"] * np.clip(ch.get("vocalActivity", ch["unlabelledVocal"]), 0, 1)
        if modern:
            voc = np.clip(voc*(.28+np.maximum(ch.get("nativeRenewal",0),.40*ch.get("nativeFrication",np.zeros(len(g))))),0,1)
        name = signal("vocal.unlabelled", smooth(voc, 0.12))
        path = asset(cache, "glyph", [VERSION, p["palette"], W, H], lambda: glyph_image(p["palette"], W, H))
        layers.append({"kind": "image", "asset": path, "rect": [0.08,.23,.27,.25] if modern and face else [0.3,0.25,.4,.32],
                       "values": {"opacity": 0.0, "glow": 0.8},
                       "routes": [{"signal": name, "parameter": "opacity", "combine": "add",
                                   "amount": .38 if karaoke and face else .85},
                                  {"signal": s_beat, "parameter": "scale", "combine": "add",
                                   "amount": round(0.08 * depth, 4)}]})
    if modern:
        if protected := protection.get("overlay"):
            layers.append({"kind":"image","asset":protected,"rect":art_rect})
        if not karaoke and lyrics and (box := layout.get("lyrics")):
            reading = asset(cache,"reading-panel",[2],_slate)
            x,y,w,h = box
            # Feather the surround well beyond the text block. The outline
            # and stable reading region continue to carry legibility.
            layers.append({"kind":"image","asset":reading,"rect":[x-.025,y-.042,w+.050,h+.084],
                           "values":{"opacity":.63 if framed else .81}})
    for kind, path in (("waveform", equaliser), ("visor", face)):
        if path:
            layers.append({"kind": kind, "asset": str(Path(path).resolve())})
    if not modern and (protected := protection.get("overlay")):
        layers.append({"kind":"image","asset":protected,"rect":art_rect})
    if lyrics:
        text_routes = [] if modern else [{"signal":s_energy,"parameter":"glow","combine":"add",
                                          "amount":round(.35*depth,4)}]
        if "vocalPitch" in ch and not ctl["reducedMotion"]:
            activity = smooth(ch.get("vocalActivity", np.ones(len(g))), 0.18)
            weight = np.zeros(len(g))
            for scene in scenes:
                if scene["typography"]["pitchFollow"]:
                    weight[(g >= scene["start"]) & (g < scene["end"])] = (
                        scene["budget"]["lyric"] if modern else 1 if scene.get("vocalDelivery") == "sustained" else .55)
            pitch = signal("vocal.pitch", smooth(ch["vocalPitch"]) * activity * smooth(weight), 0.01)
            # relative movement of the stable lyric layout: up for higher notes, at most ~2.5% of the height
            text_routes.append({"signal": pitch, "parameter": "y", "combine": "add",
                                "amount": (-.016 if ctl["pitch"]=="expressive" else -.008) if modern else
                                          round(-.025*min(1.,depth+.2),4)})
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


def visual_layout(inputs, width, height, creative, seed):
    """Allocate image, character and reading regions independently of scene motion."""
    art = inputs.artwork or {}
    framed = bool(inputs.identity.get("cover"))
    lyrics = bool(inputs.words)
    face = bool(inputs.character.get("enabled"))
    portrait = height > width
    if not framed:
        return dict(artFrame=None, lyrics=[.10,.61,.80,.30], visor=[.50,.34,.50],
                    choice="procedural-reading-region")
    if not lyrics and not face:
        return dict(artFrame=[.025,.025,.95,.95],lyrics=None,visor=None,choice="contained-artwork")
    if portrait:
        return dict(artFrame=[.07,.037,.86,.53 if face else .59],
                    lyrics=[.08,.72 if face else .68,.84,.22 if face else .25],
                    visor=[.50,.634,.24],choice="portrait-artwork-and-caption")
    # Keep authored pixels clear of other signifiers. Swap sides as a
    # seeded composition choice only at higher creativity.
    left = creative < 2 or seed % 2 == 0
    return dict(artFrame=[.035 if left else .395,.045,.57,.91],
                lyrics=[.637 if left else .035,.48 if face else .28,.325,.43 if face else .57],
                visor=[.7995 if left else .1975,.255,.30],
                choice="artwork-left" if left else "artwork-right",
                quietBand=art.get("quietBand"))


COMPOSITIONS = ("auto", "artwork", "protogen", "hybrid", "legacy")
FRAMING = ("auto", "cover", "fit")


def composition_mode(settings, has_artwork):
    selected = settings.get("compositionMode", "legacy")
    if selected == "auto":
        if has_artwork:
            return "hybrid" if settings.get("face") else "artwork"
        return "protogen" if settings.get("face") else "artwork"
    return selected


def show_face(settings, mode):
    if settings.get("compositionMode") in ("protogen", "hybrid"):
        return settings.get("compositionFace") is not False
    return mode != "artwork" and bool(settings.get("face"))


def composition_layout(settings, art, words, width, height, *, has_artwork):
    """One full-frame stage with stable caption and optional face coordinates."""
    mode = composition_mode(settings,has_artwork)
    canvas = [0.,0.,1.,1.]
    foreground = art or {}
    show_art = has_artwork and mode != "protogen"
    frame = canvas if show_art else None
    framing = settings.get("artworkFraming","auto")
    if framing == "auto":
        # A substantial crop can remove text, faces or painterly context even
        # when only some of that content could be detected automatically.
        source = foreground.get("source")
        ratio = (source["width"]/source["height"])/(width/height) if source else 1.
        framing = "cover" if abs(math.log(ratio)) <= .018 else "fit"
    if show_art and (source := foreground.get("source")):
        if framing == "fit":
            frame = _contain(canvas,source,width,height)
        else:
            ratio = (source["width"]/source["height"])/(width/height)
            if 1/16 < ratio < 16:
                w,h = max(1.,ratio),max(1.,1/ratio)
                frame = [(1-w)/2,(1-h)/2,w,h]
    count = settings.get("lineCount",2)
    height_budget = min(.49,(.095 if width>height else .063)*count+.045)
    # Anchor successive pages to one baseline. Preserve an explicit centered
    # typography setting from a project.
    center = settings.get("lyricPosition") == "center"
    text_top = .50-height_budget/2 if center else .936-height_budget
    caption = [.06,text_top,.88,height_budget] if words else None

    visor = None
    if show_face(settings,mode):
        location = settings.get("facePlacement","upper")
        hybrid = mode == "hybrid" and show_art
        scale = (.52 if hybrid else 1.05) if width>height else (.62 if hybrid else .95)
        requested = settings.get("faceScale",.62)
        # Reuse the user's size dial. A full-screen character may use the
        # entire allowed width. A hybrid must leave room for the original art.
        scale = min(scale,requested)
        face_y = {"upper":.39,"center":.49,"lower":.62}.get(location,.39)
        if hybrid:
            face_y = {"upper":.30,"center":.43,"lower":.56}.get(location,.30)
        vertical = min(width,height*1.35)/height*scale*.34
        if caption:
            face_y = min(face_y,text_top-vertical-.025) if not center else .23
        face_y = max(vertical+.018,face_y)
        x = .5
        if hybrid:
            x = _hybrid_side(settings,foreground,frame,face_y,
                min(width,height*1.35)/width*scale*.5,vertical)
        visor = [x,face_y,scale]
    return dict(composition=mode,framing=framing,artFrame=frame,lyrics=caption,visor=visor,
                lineCount=count)


def _hybrid_side(settings, art, frame, y, half_width, half_height):
    side = settings.get("compositionSide","auto")
    candidates = (.265,.735)
    if side in ("left","right"):
        return candidates[side=="right"]
    a,b,w,h = frame
    subjects = list(art.get("faces",[]))+list(art.get("salient",[]))
    text = (art.get("protection") or {}).get("text",[])
    for polygon in text:
        xs,ys = zip(*polygon)
        subjects.append([min(xs),min(ys),max(xs)-min(xs),max(ys)-min(ys),1.])
    def overlap(x):
        return sum(strength*max(0.,min(x+half_width,a+(u+pw)*w)-max(x-half_width,a+u*w))
                   *max(0.,min(y+half_height,b+(v+ph)*h)-max(y-half_height,b+v*h))
                   for u,v,pw,ph,strength in subjects)
    return min(reversed(candidates),key=overlap)


def static_plan(layout):
    return {"schema":"protoke.scene-plan/2","version":2,"seed":0,"layout":layout,"still":True}


def stage_layers(layout, cover, artwork):
    rect = layout.get("artFrame")
    if rect is not None and (plate := ((artwork or {}).get("protection") or {}).get("plate") or cover):
        return [{"kind":"image","asset":str(Path(plate).resolve()),"rect":rect}]
    return [{"kind":"solid","color":[0,0,0,1]}]


def plan26(inputs, *, intensity="moderate", creativity="high", aesthetic="elegant", seed=1,
           profile="cinematic", reduced_motion=False, reduced_flashing=True, artwork_mode="protect",
           pitch="subtle", width=1920, height=1080, locks=(), previous=None, composition=None):
    """Plan a song, its sections, reading layout and character intent on the master clock."""
    from bisect import bisect_left
    from director_inputs import PLAN

    structure = inputs.structure
    result = plan(structure, intensity=intensity, creativity=creativity, aesthetic=aesthetic,seed=seed,
                  words=inputs.words,acoustic=inputs.acoustic,artwork=inputs.artwork,
                  has_artwork=bool(inputs.identity.get("cover")),reduced_motion=reduced_motion,
                  width=width,height=height)
    result["schema"] = PLAN
    result["version"] = 2 if composition else 1
    ctl = result["controls"]
    ctl.update(profile=profile,reducedFlashing=bool(reduced_flashing),artwork=artwork_mode,pitch=pitch,locks=list(locks))
    creative = CREATIVITY[creativity]
    depth = INTENSITY[intensity]
    result["layout"] = composition or visual_layout(inputs,width,height,creative,seed)
    if composition:
        if composition["artFrame"] is not None:
            result["background"] = "artwork"
        else:
            result["background"] = "procedural"
        # Legibility and emphasis are independent of saturated effect palettes.
        result["typography"].update(active="#FFFFFF",inactive="#E9EBF3")
    result["inputs"] = inputs.metadata()
    starts = [p["start"] for p in inputs.phrases]
    active = result["scenes"]
    for i,scene in enumerate(active):
        a,b = scene["start"],scene["end"]
        source = structure["sections"][i]
        phrases = inputs.phrases[bisect_left(starts,a):bisect_left(starts,b)]
        rapid = bool(phrases and sum(p["density"] >= 4.3 for p in phrases) / len(phrases) >= .42)
        quiet = scene["role"] in ("intro","quiet","outro","breakdown")
        trust = min(1.,.52*source.get("novelty",.2)+.48*source.get("rhythmicConfidence",.35))
        if i and trust < .24 and scene["role"] not in ("drop","build","outro"):
            scene["motif"] = active[i-1]["motif"]
            scene["palette"] = active[i-1]["palette"]
        if scene["role"] == "flow" and creative >= 2 and i and source.get("bpm") and structure["sections"][i-1].get("bpm"):
            before = structure["sections"][i-1]["bpm"]
            if abs(before-source["bpm"]) / before > .16 and trust >= .29:
                scene["camera"] = "creep"
        travel = (.42 if quiet else .69 if rapid else 1.) if not reduced_motion else 0.
        scene["budget"] = dict(camera=round(travel,3), atmosphere=round(.3+.44*scene["depth"],3),
                               lyric=0. if rapid or reduced_motion else (.62 if quiet else .9),
                               light=round((.39 if quiet else .75)*(.58+.42*scene["depth"]),3))
        scene["transition"] = {"kind":"fade","seconds":min(1.7,max(.55,.18*(b-a)))}
        scene["evidence"] = dict(change=round(trust,3),tempo=source.get("bpm"),arrangement=source.get("arrangement",{}),
                                 rapidReading=rapid)
        scene["character"] = dict(gaze=round((.27 if rapid else .46) * math.sin(seed*.735+i*1.014),4),
                                  movement=round((.44 if quiet else .72+.19*scene["depth"])*(.65+.25*depth),4),
                                  light=round(.76+.18*scene["depth"],4))
        scene["typography"]["pitchFollow"] = bool(scene["budget"]["lyric"] and pitch != "off")
    if active:
        active[-1]["end"] = structure["duration"]
    if previous:
        if "palette" in locks and previous["controls"]["aesthetic"] == aesthetic:
            for field in ("palette","typography"):
                result[field] = previous[field]
            for a,b in zip(active,previous["scenes"]):
                a["palette"] = b["palette"]
        if ("layout" in locks and previous.get("format") == result["format"]
                and (not composition or composition == previous["layout"])):
            result["layout"] = previous["layout"]
        if "character" in locks:
            for a,b in zip(active,previous["scenes"]):
                a["character"] = b["character"]
    if reduced_flashing:
        result["limits"]["maxLuminancePulsesPerSecond"] = 1.65
        result["limits"]["maxExposureStep"] = .06
    return result


def _contain(frame, source, width, height):
    x,y,w,h = frame
    ratio = (source["width"]/source["height"])/(width/height)
    dw,dh = min(w,h*ratio),min(h,w/ratio)
    return [x+(w-dw)/2,y+(h-dh)/2,dw,dh]


def _slate():
    """Soft edge for the static reading panel, independent of artwork dimensions."""
    import numpy as np
    y,x = np.mgrid[0:256,0:384]
    dx = (x - 191.5) / 191.5
    dy = (y - 127.5) / 127.5
    radius = (abs(dx)**4 + abs(dy)**4)**.25
    a = np.clip((1-radius)/.39,0,1)
    rgba = np.zeros((256,384,4),dtype=np.float32)
    rgba[...,3] = a*a*(3-2*a)
    rgba[...,:3] = .026,.031,.048
    return rgba
