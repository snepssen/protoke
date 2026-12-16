"""Artwork interpretation for compositing: subject cut-out, background plate, rim-light sectors.

The user's file is never modified.  From it Protoke derives, at the artwork's own aspect ratio (so the
renderer's cover-fit keeps every layer aligned):

  subject.png      the subject with a feathered alpha (drawn undistorted above effects)
  background.png   the artwork with the subject region filled from its surroundings (for parallax and
                   background-only distortion)
  rim-<n>.png      six angular sectors of a soft outline glow around the subject, so light can travel
                   along the silhouette and each sector can follow a different audio channel
  analysis.json    method, coverage, faces, salient boxes, palette, light direction, quiet text area

Subject masks come from Apple's Vision framework through `protokealign artwork-mask` (OS-provided, no
downloaded weights).  Elsewhere, or when Vision finds nothing, a colour-contrast heuristic is tried and
only used when its result is compact and plausibly sized; otherwise there is no subject and the director
uses the whole artwork.  Decoding uses FFmpeg and encoding a small PNG writer; no new dependency.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

VERSION = 3
SECTORS = 6
MAX_SIDE = 2048


def _np():
    import numpy as np
    return np


def _probe(ffprobe, path):
    out = subprocess.run([ffprobe, "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
                          "-of", "json", str(path)], capture_output=True, text=True, check=True)
    s = json.loads(out.stdout)["streams"][0]
    return int(s["width"]), int(s["height"])


def _decode(ffmpeg, path, w, h, gray=False):
    np = _np()
    fmt = "gray" if gray else "rgba"
    out = subprocess.run([ffmpeg, "-v", "error", "-i", str(path), "-frames:v", "1", "-vf", f"scale={w}:{h}:flags=area",
                          "-f", "rawvideo", "-pix_fmt", fmt, "-"], capture_output=True, check=True).stdout
    a = np.frombuffer(out, dtype=np.uint8).astype(np.float32) / 255
    return a.reshape(h, w) if gray else a.reshape(h, w, 4)


def blur(a, r):
    """Separable box blur applied twice (approximately Gaussian), edge-clamped."""
    np = _np()
    r = max(1, int(r))
    for _ in range(2):
        for axis in (0, 1):
            pad = [(0, 0)] * a.ndim
            pad[axis] = (r + 1, r)
            c = np.cumsum(np.pad(a, pad, mode="edge"), axis=axis)
            n = a.shape[axis]
            hi = np.take(c, range(2 * r + 1, 2 * r + 1 + n), axis=axis)
            lo = np.take(c, range(0, n), axis=axis)
            a = (hi - lo) / (2 * r + 1)
    return a


def heuristic_mask(img):
    """Colour contrast against the border with a centre prior; returns (mask, confidence) or (None, 0)."""
    np = _np()
    h, w, _ = img.shape
    rgb = img[..., :3]
    border = np.concatenate([rgb[:h // 12].reshape(-1, 3), rgb[-h // 12:].reshape(-1, 3),
                             rgb[:, :w // 12].reshape(-1, 3), rgb[:, -w // 12:].reshape(-1, 3)])
    ref = np.median(border, axis=0)
    d = np.sqrt(((rgb - ref) ** 2).sum(axis=2))
    y, x = np.mgrid[0:h, 0:w]
    prior = np.exp(-(((x - w / 2) / (0.45 * w)) ** 2 + ((y - h / 2) / (0.5 * h)) ** 2))
    s = blur(d * prior, max(2, w // 200))
    thr = np.percentile(s, 70)
    m = (s > thr).astype(np.float32)
    m = blur(m, max(2, w // 150)) > 0.5
    cover = float(m.mean())
    if not 0.06 <= cover <= 0.6:
        return None, 0.0
    # compactness: share of the mask inside its bounding box
    ys, xs = np.nonzero(m)
    box = (ys.max() - ys.min() + 1) * (xs.max() - xs.min() + 1)
    compact = m.sum() / box
    if compact < 0.35:
        return None, 0.0
    return m.astype(np.float32), round(float(0.4 * compact), 2)


def palette(img, k=5, seed=3):
    np = _np()
    rng = np.random.default_rng(seed)
    px = img[..., :3].reshape(-1, 3)
    px = px[rng.choice(len(px), size=min(len(px), 20000), replace=False)]
    c = px[rng.choice(len(px), size=k, replace=False)]
    for _ in range(12):
        lab = ((px[:, None] - c[None]) ** 2).sum(-1).argmin(1)
        c = np.array([px[lab == i].mean(0) if (lab == i).any() else c[i] for i in range(k)])
    weight = np.bincount(lab, minlength=k) / len(lab)
    order = np.argsort(-weight)
    return [{"rgb": [round(float(v), 3) for v in c[i]], "weight": round(float(weight[i]), 3)} for i in order]


def analyse(path, cache, ffmpeg, ffprobe, cli=None):
    """Derived artwork layers (cached by the file's bytes). Returns a dict for the director."""
    from director import _png
    np = _np()
    data = Path(path).read_bytes()
    key = hashlib.sha256(data + json.dumps([VERSION, bool(cli)]).encode()).hexdigest()[:24]
    root = Path(cache) / key
    report = root / "analysis.json"
    if report.is_file():
        try:
            return json.loads(report.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            pass
    root.mkdir(parents=True, exist_ok=True)
    W, H = _probe(ffprobe, path)
    scale = min(1.0, MAX_SIDE / max(W, H))
    w, h = max(2, int(W * scale) // 2 * 2), max(2, int(H * scale) // 2 * 2)
    img = _decode(ffmpeg, path, w, h)
    result = {"version": VERSION, "width": w, "height": h, "source": {"width": W, "height": H}}
    mask, confidence, method, faces, salient = None, 0.0, "none", [], []
    if cli and os.path.exists(cli):
        with tempfile.TemporaryDirectory() as tmp:
            mpath, rpath = Path(tmp) / "mask.png", Path(tmp) / "report.json"
            r = subprocess.run([cli, "artwork-mask", "--image", str(path), "--mask", str(mpath), "--report", str(rpath)],
                               capture_output=True, text=True)
            if r.returncode == 0 and rpath.is_file():
                rep = json.loads(rpath.read_text())
                faces, salient = rep.get("faces", []), rep.get("salient", [])
                if mpath.is_file() and rep.get("instances", 0) > 0:
                    mask = _decode(ffmpeg, mpath, w, h, gray=True)
                    method, confidence = rep.get("method", "Vision"), 0.85
    if mask is None:
        mask, confidence = heuristic_mask(img)
        method = "colour-contrast heuristic" if mask is not None else "none"
    for f in faces:  # keep detected faces out of the distorted background
        if mask is not None and len(f) >= 4:
            x0, y0, fw, fh = int(f[0] * w), int(f[1] * h), int(f[2] * w), int(f[3] * h)
            mask[max(0, y0):y0 + fh, max(0, x0):x0 + fw] = 1.0
    cover = float(mask.mean()) if mask is not None else 0.0
    result.update(method=method, confidence=confidence, coverage=round(cover, 3), faces=faces, salient=salient,
                  palette=palette(img))
    lum = img[..., :3] @ np.array([0.2126, 0.7152, 0.0722])
    yy, xx = np.mgrid[0:h, 0:w]
    result["light"] = [round(float((lum * (xx / w - 0.5)).sum() / lum.sum()), 3),
                       round(float((lum * (yy / h - 0.5)).sum() / lum.sum()), 3)]
    busy = blur(np.abs(np.diff(lum, axis=1, prepend=lum[:, :1])) + np.abs(np.diff(lum, axis=0, prepend=lum[:1])), 8)
    if mask is not None:
        busy = busy + blur(mask, 16)
    thirds = [float(busy[int(h * a):int(h * b)].mean()) for a, b in ((0, 1 / 3), (1 / 3, 2 / 3), (2 / 3, 1))]
    result["quietBand"] = ("upper", "center", "lower")[int(np.argmin(thirds))]
    if mask is None or not 0.03 <= cover <= 0.85:
        result["subject"] = None
        report.write_text(json.dumps(result), encoding="utf-8")
        return result
    soft = np.clip(blur(mask, max(1, w // 700)), 0, 1)
    solid = (mask > 0.5).astype(float)
    # the cut-out keeps a margin of the original picture around the silhouette, so thin parts the mask
    # just misses (a fingertip, hair) travel with the subject instead of staying behind on the plate
    margin = max(2, w // 45)
    carried = np.clip(blur((blur(solid, margin) > 0.04).astype(float), margin // 3), 0, 1)
    _png(root / "subject.png", np.concatenate([img[..., :3], carried[..., None]], axis=2))
    # background plate: fill a region wider than the cut-out from its surroundings, so no remnant of the
    # subject is left on the plate when the two layers move slightly apart
    grown = np.clip(blur((blur(solid, max(3, w // 28)) > 0.03).astype(float), max(2, w // 160)), 0, 1)
    keep = 1 - grown
    fill = img[..., :3].copy()
    for r in (w // 12, w // 40, w // 120):
        num = blur(img[..., :3] * keep[..., None], max(2, r))
        den = blur(keep, max(2, r))[..., None]
        est = num / np.maximum(den, 1e-4)
        fill = np.where(den > 0.02, est, fill)
    plate = img[..., :3] * keep[..., None] + fill * grown[..., None]
    _png(root / "background.png", np.concatenate([plate, np.ones((h, w, 1))], axis=2))
    # soft outline glow outside the silhouette, split into angular sectors around the subject centre
    outside = np.clip((blur(mask, max(2, w // 110)) - soft) * 2.5, 0, 1) * (1 - soft)
    inside = np.clip(soft * (1 - blur(mask, max(1, w // 400))) * 3, 0, 1)
    halo = np.clip(outside + 0.6 * inside, 0, 1)
    ys, xs = np.nonzero(mask > 0.5)
    cy, cx = ys.mean(), xs.mean()
    ang = np.arctan2(yy - cy, xx - cx)
    rims = []
    for n in range(SECTORS):
        centre = -np.pi + (n + 0.5) * 2 * np.pi / SECTORS
        d = np.angle(np.exp(1j * (ang - centre)))
        weight = np.clip(np.cos(d * SECTORS / 2), 0, 1) ** 2
        a = np.clip(halo * weight, 0, 1)
        out = root / f"rim-{n}.png"
        _png(out, np.concatenate([np.ones((h, w, 3)), a[..., None]], axis=2))
        rims.append(str(out))
    result.update(subject=str(root / "subject.png"), background=str(root / "background.png"), rim=rims,
                  centre=[round(float(cx / w), 3), round(float(cy / h), 3)])
    report.write_text(json.dumps(result), encoding="utf-8")
    return result
