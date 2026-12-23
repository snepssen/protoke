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

import lyric_sync
import performance_timing

VERSION = 6
SECTORS = 6
MAX_SIDE = 2048
MAX_PLATE_SIDE = 4096


def protection_path(path):
    return Path(path).with_suffix(".protect.png")


def input_identity(path):
    manual = protection_path(path)
    return [performance_timing.identity(path), performance_timing.identity(manual) if manual.is_file() else None]


def _np():
    import numpy as np
    return np


def _probe(ffprobe, path):
    out = subprocess.run([ffprobe, "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
                          "-of", "json", str(path)], capture_output=True, text=True, check=True, timeout=12)
    s = json.loads(out.stdout)["streams"][0]
    if not (int(s["width"]) > 0 and int(s["height"]) > 0):
        raise ValueError("The picture is damaged.")
    return int(s["width"]), int(s["height"])


def _decode(ffmpeg, path, w, h, gray=False, scaling="area"):
    np = _np()
    fmt = "gray" if gray else "rgba"
    out = subprocess.run([ffmpeg, "-v", "error", "-i", str(path), "-frames:v", "1", "-vf", f"scale={w}:{h}:flags={scaling}",
                          "-f", "rawvideo", "-pix_fmt", fmt, "-"], capture_output=True, check=True, timeout=20).stdout
    a = np.frombuffer(out, dtype=np.uint8).astype(np.float32) / 255
    return a.reshape(h, w) if gray else a.reshape(h, w, 4)


def fill_polygon(mask, points):
    """Scan-convert a normalised polygon into a local slice of the mask."""
    np = _np()
    h, w = mask.shape
    poly = np.clip(np.asarray(points, dtype=float), 0, 1) * (w, h)
    x0, y0 = np.floor(poly.min(axis=0)).astype(int)
    x1, y1 = np.ceil(poly.max(axis=0)).astype(int)
    y, x = np.ogrid[y0:y1, x0:x1]
    interior = np.zeros((y1 - y0, x1 - x0), dtype=bool)
    for (ax, ay), (bx, by) in zip(poly, np.roll(poly, -1, axis=0)):
        if ay != by:
            interior ^= ((ay > y + 0.5) != (by > y + 0.5)) & (x + 0.5 < ax + (bx - ax) * (y + 0.5 - ay) / (by - ay))
    mask[y0:y1, x0:x1] |= interior


def protection(ffmpeg, ffprobe, path, root, source_size, polygons, *, foreground=None, faces=(), reliable=False):
    """Restore straight-alpha pixels over effects. The underlying source is always stationary."""
    from director import _png

    np = _np()
    W, H = source_size
    scale = min(1.0, MAX_PLATE_SIDE / max(W, H))
    w, h = max(1, round(W * scale)), max(1, round(H * scale))
    image = _decode(ffmpeg, path, w, h, scaling="lanczos")
    influence = np.zeros((h, w), dtype=bool)
    for polygon in polygons:
        fill_polygon(influence, polygon)
    for x,y,bw,bh,*_ in faces:
        fill_polygon(influence,[(x,y),(x+bw,y),(x+bw,y+bh),(x,y+bh)])
    if foreground is not None:
        yy = np.minimum((np.arange(h)*foreground.shape[0]/h).astype(int),foreground.shape[0]-1)
        xx = np.minimum((np.arange(w)*foreground.shape[1]/w).astype(int),foreground.shape[1]-1)
        influence |= foreground[yy[:,None],xx] >= .45
    # Leave room for shadows, outlines and the resampling footprint at preview size.
    pad = max(2, round(min(w, h) * 0.010))
    expanded = blur(influence.astype(np.float32), pad) > 0.0001
    edge = max(1, round(min(w, h) * 0.035))
    expanded[:edge] = expanded[-edge:] = True
    expanded[:, :edge] = expanded[:, -edge:] = True
    # Geometry can cover only part of ornamental lettering. Reserve both
    # common typography bands and widen them when no geometry was available.
    expanded[:round(h * (0.23 if polygons else 0.27))] = True
    expanded[round(h * (0.90 if polygons else 0.86)):] = True
    manual = protection_path(path)
    if manual.is_file():
        if _probe(ffprobe, manual) != (W, H):
            raise ValueError("The artwork protection mask must match the artwork’s pixel dimensions.")
        expanded |= _decode(ffmpeg, manual, w, h, gray=True) >= 0.5
    feather = max(1, round(min(w, h) * 0.003))
    alpha = np.maximum(blur(expanded.astype(np.float32), feather), expanded)
    plate = root / "original.png"
    # Flatten source transparency consistently for the stationary base and its restoration layer.
    if scale < 1 or np.any(image[..., 3] < 1):
        image[..., :3] *= image[..., 3:4]
        image[..., 3] = 1
        _png(plate, image)
    else:
        plate = Path(path).resolve()
    overlay = root / "protected.png"
    image[...,3] = alpha
    _png(overlay,image)
    motion = None
    if reliable and (polygons or manual.is_file()):
        # A guard wider than the permitted layer travel protects edges even if
        # the plate is translated. Local detail is also excluded when OCR
        # misses decorative lettering. No uncovered image region is invented.
        margin = max(3,round(min(w,h)*.019))
        lum = image[...,:3] @ np.array([.2126,.7152,.0722],dtype=np.float32)
        detail = np.abs(np.diff(lum,axis=1,prepend=lum[:,:1])) + np.abs(np.diff(lum,axis=0,prepend=lum[:1]))
        rough = blur(detail,max(2,round(min(w,h)*.004))) > .035
        banned = blur((expanded|rough).astype(np.float32),margin) > .0001
        safe = ~banned
        if safe.mean() >= .045:
            image[...,3] = blur(safe.astype(np.float32),max(2,margin//3))*safe
            motion = root/"safe-motion.png"
            _png(motion,image)
    return {"schema": "protoke.artwork-protection/1", "mode": "stationary-source", "origin": "top-left",
            "text": polygons, "edgeInset": round(edge / min(w,h),5), "fallbackBands": not bool(polygons),
            "manual": manual.is_file(), "plate": str(plate), "overlay": str(overlay),
            "safeMotion":str(motion) if motion else None,"coverage":round(float(expanded.mean()),5)}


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


def analyse(path, cache, ffmpeg, ffprobe, cli=None, identity=None):
    """Derived artwork layers (cached by the file's bytes). Returns a dict for the director."""
    from director import _png
    np = _np()
    identity = identity or input_identity(path)
    tool = performance_timing.identity(cli) if cli and os.path.isfile(cli) else None
    key = hashlib.sha256(json.dumps([VERSION, identity, tool]).encode()).hexdigest()[:24]
    root = Path(cache) / key
    report = root / "analysis.json"
    if report.is_file():
        try:
            cached = json.loads(report.read_text(encoding="utf-8"))
            # Identical artwork may have been relinked or packed on another volume.
            if cached["protection"]["originalAsset"]:
                cached["protection"]["plate"] = str(Path(path).resolve())
            assets = [cached["protection"].get(k) for k in ("plate","overlay","safeMotion")]
            if all(Path(asset).is_file() for asset in assets if asset):
                return cached
        except (OSError, KeyError, ValueError):
            pass
    root.mkdir(parents=True, exist_ok=True)
    W, H = _probe(ffprobe, path)
    scale = min(1.0, MAX_SIDE / max(W, H))
    w, h = max(2, int(W * scale) // 2 * 2), max(2, int(H * scale) // 2 * 2)
    img = _decode(ffmpeg, path, w, h)
    result = {"version": VERSION, "width": w, "height": h, "source": {"width": W, "height": H}}
    mask, confidence, method, faces, salient, text = None, 0.0, "none", [], [], []
    if cli and os.path.exists(cli):
        with tempfile.TemporaryDirectory() as tmp:
            mpath, rpath = Path(tmp) / "mask.png", Path(tmp) / "report.json"
            try:
                subprocess.run([cli, "artwork-mask", "--image", str(path), "--mask", str(mpath), "--report", str(rpath)],
                               capture_output=True, timeout=28)
            except (OSError, subprocess.TimeoutExpired):
                pass
            if rpath.is_file():
                rep = json.loads(rpath.read_text())
                faces, salient = rep.get("faces", []), rep.get("salient", [])
                text = rep.get("textPolygons", [])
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
    luminance = max(1e-8,float(lum.sum()))
    result["light"] = [round(float((lum*(xx/w-.5)).sum()/luminance),3),
                       round(float((lum*(yy/h-.5)).sum()/luminance),3)]
    busy = blur(np.abs(np.diff(lum, axis=1, prepend=lum[:, :1])) + np.abs(np.diff(lum, axis=0, prepend=lum[:1])), 8)
    if mask is not None:
        busy = busy + blur(mask, 16)
    thirds = [float(busy[int(h * a):int(h * b)].mean()) for a, b in ((0, 1 / 3), (1 / 3, 2 / 3), (2 / 3, 1))]
    result["quietBand"] = ("upper", "center", "lower")[int(np.argmin(thirds))]
    reliable = method == "Vision foreground instance mask" and .03 <= cover <= .75
    result["protection"] = protection(ffmpeg,ffprobe,path,root,(W,H),text,
                                      foreground=mask if reliable else None,faces=faces,reliable=reliable)
    result["quietBands"] = [round(v,5) for v in thirds]
    result["textDetector"] = "Vision line and character geometry" if text else "fallback protection bands"
    result["protection"]["originalAsset"] = result["protection"]["plate"] == str(Path(path).resolve())
    result["assetIdentity"] = identity
    result["regions"] = {"faces": faces, "supportingObjects": salient, "brandingAndTypography": text,
                         "decorativeFrame": result["protection"]["edgeInset"], "foreground": bool(mask is not None)}
    # Prefer existing bright, colourful details off-axis for light accents.
    # The restoration layer still protects any typography crossing an accent.
    rgb = img[..., :3]
    score = blur(lum * (rgb.max(axis=2) - rgb.min(axis=2)), max(1, w // 65))
    if mask is not None:
        score *= 1 - np.clip(mask, 0, 1)
    result["lightPoints"] = []
    for left, right in ((0.09, 0.39), (0.61, 0.91)):
        x0, x1 = int(w * left), max(int(w * left) + 1, int(w * right))
        y0, y1 = int(h * 0.24), max(int(h * 0.24) + 1, int(h * 0.72))
        tile = score[y0:y1, x0:x1]
        iy, ix = np.unravel_index(tile.argmax(), tile.shape)
        x, y = x0 + ix, y0 + iy
        if score[y, x] >= 0.035:
            result["lightPoints"].append({"x": round(x / w, 4), "y": round(y / h, 4),
                                         "rgb": [round(float(c), 3) for c in rgb[y, x]]})
    if mask is None or not 0.03 <= cover <= 0.85:
        result["subject"] = None
        lyric_sync.write_json(report, result)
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
                  subjectSHA256=hashlib.sha256(np.packbits(solid.astype(bool)).tobytes()).hexdigest(),
                  centre=[round(float(cx / w), 3), round(float(cy / h), 3)])
    lyric_sync.write_json(report, result)
    return result
