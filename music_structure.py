"""Musical structure on the master clock, built on the existing stem evidence.

Input is the evidence `stem_evidence.analyse` already measures (master features at 10/20 ms, optional
stem features) plus, when available, the acoustic performance timeline (vocal activity, pitch,
unlabelled vocal events).  Output is a versioned, renderer-independent document:

  continuous channels   energy, bass, drums, brightness, tension, vocal activity, relative vocal pitch,
                        unlabelled vocal activity, beat and downbeat pulses (50 ms grid)
  discrete events       beats, downbeats, section boundaries and transitions (drop, breakdown, lift, cut)
  sections              start/end, repetition label, energy, vocal presence and character tags

Every estimate carries a confidence and a method.  Nothing assumes verse-chorus form or a constant
tempo: tempo is tracked locally, sections come from novelty in a banded self-similarity matrix of
beat-synchronous timbre and chroma (memory O(beats x band)), and repetition labels come from
diagonal similarity between sections.  Downbeats assume groups of four beats and say how sure they are.
Times are seconds on the master clock.  NumPy is the existing optional `music` dependency.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

VERSION = 2
GRID = 0.05


def _np():
    import numpy as np
    return np


def _norm(x, lo=5, hi=95):
    np = _np()
    if not len(x):
        return x
    a, b = np.percentile(x, lo), np.percentile(x, hi)
    return np.clip((x - a) / max(b - a, 1e-9), 0, 1)


def onset_envelope(features, step):
    np = _np()
    flux = np.log1p(1000 * features["flux"].astype(np.float64))
    bass = np.log1p(1000 * features["bassFlux"].astype(np.float64))
    o = flux + 0.5 * bass
    w = max(1, int(round(0.5 / step)))
    local = np.convolve(o, np.ones(2 * w + 1) / (2 * w + 1), mode="same")
    return np.maximum(0, o - local)


def tempo_track(o, step, window=8.0, hop=2.0):
    """Local tempo (BPM) by windowed autocorrelation with a broad prior around 120 BPM."""
    np = _np()
    lags = np.arange(int(60 / 200 / step), int(60 / 60 / step) + 1)
    bpm = 60 / (lags * step)
    prior = np.exp(-0.5 * (np.log2(bpm / 120) / 0.9) ** 2)
    n, w, h = len(o), int(window / step), int(hop / step)
    centres, tempi, conf = [], [], []
    for start in range(0, max(1, n - w + 1), h):
        seg = o[start:start + w] - o[start:start + w].mean()
        denom = (seg ** 2).sum() + 1e-12
        ac = np.array([(seg[:-lag] * seg[lag:]).sum() / denom for lag in lags])
        score = ac * prior
        i = int(score.argmax())
        centres.append((start + w / 2) * step)
        tempi.append(bpm[i])
        conf.append(float(np.clip(ac[i] / 0.5, 0, 1)))
    tempi = np.array(tempi)
    # resolve octave flips against the running median so a steady song does not jitter between 70 and 140
    med = np.median(tempi)
    for i, t in enumerate(tempi):
        for f in (0.5, 2.0, 2 / 3, 1.5):
            if abs(np.log2(t * f / med)) < abs(np.log2(tempi[i] / med)) - 0.25:
                tempi[i] = t * f
    if len(tempi) >= 3:
        tempi = np.array([np.median(tempi[max(0, i - 1):i + 2]) for i in range(len(tempi))])
    return np.array(centres), tempi, np.array(conf)


def track_beats(o, step, centres, tempi, tightness=100.0):
    """Dynamic-programming beat tracker (Ellis 2007) with a locally varying period."""
    np = _np()
    n = len(o)
    period = np.interp(np.arange(n) * step, centres, 60 / tempi) / step
    oz = o / (o.std() + 1e-9)
    score = oz.copy()
    back = -np.ones(n, dtype=int)
    for t in range(n):
        p = period[t]
        lo, hi = int(t - 2 * p), int(t - p / 2)
        if hi <= 0:
            continue
        lo = max(0, lo)
        prev = np.arange(lo, hi)
        pen = -tightness * np.log((t - prev) / p) ** 2
        cand = score[lo:hi] + pen
        k = int(cand.argmax())
        score[t] = oz[t] + cand[k]
        back[t] = lo + k
    tail = n - int(period[-1])
    t = tail + int(score[max(0, tail):].argmax()) if tail < n else int(score.argmax())
    beats = []
    while t >= 0:
        beats.append(t)
        t = back[t]
    return np.array(beats[::-1]) * step


def downbeats(beats, features, step, meter=4):
    """Bar phase from bass energy and onset strength at beats; returns indices and a confidence."""
    np = _np()
    idx = np.clip((beats / step).astype(int), 0, len(features["rms"]) - 1)
    accent = _norm(np.log1p(features["bass"][idx].astype(np.float64) * 100)) + _norm(features["bassFlux"][idx].astype(np.float64))
    scores = np.array([accent[k::meter].mean() if len(accent[k::meter]) else 0 for k in range(meter)])
    best = int(scores.argmax())
    spread = scores.std() + 1e-9
    confidence = float(np.clip((scores[best] - np.median(scores)) / (3 * spread + 0.05), 0, 1))
    return list(range(best, len(beats), meter)), confidence


def chroma(pcm, rate, times):
    """12-bin chroma averaged over the intervals [times[i], times[i+1])."""
    np = _np()
    size, hop = 4096, 2048
    if len(pcm) < size:
        return np.zeros((max(0, len(times) - 1), 12))
    win = np.hanning(size)
    freqs = np.fft.rfftfreq(size, 1 / rate)
    band = (freqs >= 55) & (freqs <= 4000)
    pc = (np.round(12 * np.log2(freqs[band] / 440.0)) % 12).astype(int)
    frames = (len(pcm) - size) // hop + 1
    C = np.zeros((frames, 12))
    for s in range(0, frames, 256):
        e = min(frames, s + 256)
        block = np.stack([pcm[i * hop:i * hop + size] for i in range(s, e)]) * win
        mag = np.abs(np.fft.rfft(block, axis=1))[:, band]
        for k in range(12):
            C[s:e, k] = mag[:, pc == k].sum(axis=1)
    centres = (np.arange(frames) * hop + size / 2) / rate
    out = np.zeros((len(times) - 1, 12))
    for i, (a, b) in enumerate(zip(times[:-1], times[1:])):
        sel = (centres >= a) & (centres < b)
        v = C[sel].mean(axis=0) if sel.any() else C[min(frames - 1, int(a * rate / hop))]
        out[i] = v / (np.linalg.norm(v) + 1e-9)
    return out


def beat_features(beats, features, step, pcm=None, rate=24_000):
    np = _np()
    import stem_evidence
    times = np.r_[beats, beats[-1] + np.median(np.diff(beats))] if len(beats) > 1 else beats
    cols = [np.log1p(features[b].astype(np.float64) * 100) for b in stem_evidence.BANDS] + [
        features["centroid"].astype(np.float64) / 4000, features["flatness"].astype(np.float64),
        np.log1p(features["rms"].astype(np.float64) * 100)]
    if len(times) < 2:
        return np.zeros((0,len(cols)))
    timbre = np.zeros((len(times) - 1, len(cols)))
    for i, (a, b) in enumerate(zip(times[:-1], times[1:])):
        lo, hi = int(a / step), max(int(a / step) + 1, int(b / step))
        timbre[i] = [c[lo:hi].mean() for c in cols]
    timbre = (timbre - timbre.mean(0)) / (timbre.std(0) + 1e-9)
    timbre /= np.linalg.norm(timbre, axis=1, keepdims=True) + 1e-9
    parts = [timbre]
    if pcm is not None:
        parts.append(chroma(pcm, rate, times))
    return np.hstack(parts) / np.sqrt(len(parts))


def novelty(X, kernel=16, band=None):
    """Foote novelty from a banded cosine self-similarity matrix (only |i-j| <= band is formed)."""
    np = _np()
    n = len(X)
    band = band or 2 * kernel
    S = np.zeros((n, 2 * band + 1))
    for d in range(-band, band + 1):
        i = np.arange(max(0, -d), min(n, n - d))
        S[i, d + band] = (X[i] * X[i + d]).sum(axis=1)
    g = np.exp(-0.5 * (np.linspace(-1, 1, 2 * kernel) / 0.5) ** 2)
    G = np.outer(g, g) * np.outer(np.r_[-np.ones(kernel), np.ones(kernel)], np.r_[-np.ones(kernel), np.ones(kernel)])
    nov = np.zeros(n)
    for c in range(kernel, n - kernel):
        tot = 0.0
        for a in range(-kernel, kernel):
            i = c + a
            d = np.arange(-kernel, kernel) - a
            tot += (S[i, d + band] * G[a + kernel]).sum()
        nov[c] = tot
    return np.maximum(0, nov)


def _stripe(X, a0, a1, b0, b1):
    np = _np()
    m = min(a1 - a0, b1 - b0)
    if m <= 0:
        return 0.0
    return float((X[a0:a0 + m] * X[b0:b0 + m]).sum(axis=1).mean())


def sections(beats, down, X, features, step, vocal=None, min_bars=4, meter=4):
    np = _np()
    nb = len(beats)
    nb = min(nb,len(X))
    nov = novelty(X[:nb], kernel=min(16, max(4, nb // 8)))
    thr = np.median(nov) + np.median(np.abs(nov-np.median(nov))) if len(nov) else 0.
    peaks = [i for i in range(1, nb - 1) if nov[i] >= thr and nov[i] >= nov[i - 1] and nov[i] > nov[i + 1]]
    starts = sorted(set(down))
    snapped = []
    for p in sorted(peaks, key=lambda i: -nov[i]):
        s = min(starts, key=lambda d: abs(d - p)) if starts else p
        if all(abs(s - q) >= min_bars * meter for q in snapped) and min_bars * meter <= s <= nb - min_bars * meter:
            snapped.append(s)
    bounds = [0] + sorted(snapped) + [nb]
    intensity = features["intensity"].astype(np.float64)
    bassn = _norm(np.log1p(features["bass"].astype(np.float64) * 100))
    dens = features["density"].astype(np.float64) if "density" in features else features["flux"].astype(np.float64)
    densn = _norm(dens)
    bright = _norm(features["centroid"].astype(np.float64))
    t_end = len(intensity) * step
    rows = []
    for k, (a, b) in enumerate(zip(bounds[:-1], bounds[1:])):
        t0 = 0.0 if k == 0 else float(beats[a])
        t1 = float(beats[b]) if b < nb else t_end
        lo, hi = int(t0 / step), max(int(t0 / step) + 1, int(t1 / step))
        e = intensity[lo:hi]
        x = np.arange(len(e))
        slope = float(np.polyfit(x, e, 1)[0] * len(e)) if len(e) > 3 else 0.0
        rows.append({"index": k, "start": round(t0, 3), "end": round(t1, 3), "beats": [int(a), int(b)],
                     "energy": round(float(e.mean()), 3), "energySlope": round(slope, 3),
                     "bass": round(float(bassn[lo:hi].mean()), 3), "drums": round(float(densn[lo:hi].mean()), 3),
                     "brightness": round(float(bright[lo:hi].mean()), 3),
                     "vocal": round(float(vocal(t0, t1)), 3) if vocal else None,
                     "novelty": round(float(nov[a] / (nov.max() + 1e-9)), 3) if a else 1.0})
    # repetition labels from diagonal stripes of the beat self-similarity
    labels, next_label = {}, 0
    for i, r in enumerate(rows):
        best, score = None, 0.0
        for j in range(i):
            q = rows[j]
            la, lb = r["beats"][1] - r["beats"][0], q["beats"][1] - q["beats"][0]
            if min(la, lb) / max(la, lb) < 0.6:
                continue
            s = _stripe(X, q["beats"][0], q["beats"][1], r["beats"][0], r["beats"][1])
            if s > score:
                best, score = j, s
        if best is not None and score >= 0.72:
            labels[i] = labels[best]
            r["repeats"] = best
            r["repeatSimilarity"] = round(score, 3)
        else:
            labels[i] = next_label
            next_label += 1
        r["label"] = chr(65 + labels[i] % 26) + ("" if labels[i] < 26 else str(labels[i] // 26))
    # character tags (several may apply), each with a simple confidence
    energies = np.array([r["energy"] for r in rows])
    hi_e, lo_e = np.percentile(energies, 75), np.percentile(energies, 30)
    for k, r in enumerate(rows):
        tags = {}
        prev = rows[k - 1] if k else None
        nxt = rows[k + 1] if k + 1 < len(rows) else None
        if r["energy"] <= lo_e and r["drums"] < 0.45:
            tags["quiet"] = round(float(np.clip((lo_e - r["energy"]) / (lo_e + 1e-9) + 0.5, 0, 1)), 2)
        if r["vocal"] is not None and r["vocal"] < 0.15:
            tags["instrumental"] = round(1 - r["vocal"] / 0.15, 2)
        if r["energySlope"] > 0.12 and nxt and nxt["energy"] > r["energy"]:
            tags["build"] = round(float(np.clip(r["energySlope"] / 0.4, 0, 1)), 2)
        if prev and r["energy"] - prev["energy"] > 0.12 and r["bass"] > 0.45:
            tags["drop"] = round(float(np.clip((r["energy"] - prev["energy"]) / 0.3, 0, 1)), 2)
        if prev and prev["energy"] - r["energy"] > 0.12 and r["bass"] < prev["bass"]:
            tags["breakdown"] = round(float(np.clip((prev["energy"] - r["energy"]) / 0.3, 0, 1)), 2)
        if r["energy"] >= hi_e:
            tags["peak"] = round(float(np.clip((r["energy"] - hi_e) / (1 - hi_e + 1e-9) + 0.5, 0, 1)), 2)
        if k == 0 and r["energy"] < np.median(energies):
            tags["intro"] = 0.6
        if k == len(rows) - 1 and r["energy"] < np.median(energies):
            tags["outro"] = 0.6
        r["tags"] = tags
    return rows, nov


def build(evidence, timeline=None, pcm=None):
    """Structure document from evidence (and optional acoustic timeline and master PCM at 24 kHz)."""
    np = _np()
    step = evidence["stepUs"] / 1e6
    duration = evidence["durationUs"] / 1e6
    master = next(s for s in evidence["sources"].values() if s["role"] == "master")
    f = master["features"]
    o = onset_envelope(f, step)
    centres, tempi, tconf = tempo_track(o, step)
    beats = track_beats(o, step, centres, tempi)
    beats = beats[(beats >= 0) & (beats < duration)]
    down, dconf = downbeats(beats, f, step)
    X = beat_features(beats, f, step, pcm)
    g = np.arange(0,duration,GRID)
    aligned = {}
    roles = {"bass":"bass","drums":"drums","percussion":"drums","vocals":"lead",
             "backing-vocals":"backing","instrument":"instrument","accompaniment":"instrument"}
    providers = {}
    for ident,stem in evidence["sources"].items():
        key = roles.get(stem["role"])
        values = stem["features"].get("intensity")
        if key and values is not None and len(values):
            t = np.arange(len(values))*step+stem.get("offsetUs",0)/1e6
            drive = np.interp(g,t,values,left=0,right=0)
            aligned[key] = np.maximum(aligned[key],drive) if key in aligned else drive
            providers.setdefault(key,[]).append(stem.get("id",ident))
    if aligned and len(X):
        sampled = []
        last = np.r_[beats[1:],beats[-1]+.5][:len(X)]
        for values in aligned.values():
            cumulative = np.r_[0,np.cumsum(values)]
            a,b = np.searchsorted(g,beats[:len(X)]),np.searchsorted(g,last)
            sampled.append((cumulative[b]-cumulative[a])/np.maximum(1,b-a))
        arrangement = np.column_stack(sampled)
        arrangement = (arrangement-arrangement.mean(0))/(arrangement.std(0)+.16)
        arrangements = np.linalg.norm(arrangement,axis=1,keepdims=True)
        X = np.c_[X*.90,.44*arrangement/np.maximum(1,arrangements)]
    # vocal presence: the acoustic activity if available, else a vocal stem's activity
    vocal_fn, act_t, act_v = None, None, None
    if timeline and timeline.get("events"):
        act_t = np.arange(0, duration, 0.01)
        act_v = np.zeros(len(act_t))
        for e in timeline["events"]:
            act_v[(act_t >= e["start"]) & (act_t < e["end"])] = 1.0
    else:
        vs = next((s for s in evidence["sources"].values() if s["role"] in ("vocals",)), None)
        if vs:
            act_v = (np.asarray(vs["features"]["activity"]) > 0.3).astype(float)
            act_t = np.arange(len(act_v)) * step + vs.get("offsetUs", 0) / 1e6
    if act_v is not None:
        cum = np.r_[0, np.cumsum(act_v)]

        def vocal_fn(a, b):
            i, j = np.searchsorted(act_t, [a, b])
            return (cum[j] - cum[i]) / max(1, j - i)
    rows, nov = sections(beats, down, X, f, step, vocal_fn)
    # continuous channels on a 50 ms grid
    ft = np.arange(len(f["rms"])) * step

    def on_grid(x):
        return np.round(np.interp(g, ft, x), 3)

    energy = on_grid(f["intensity"].astype(float))
    bass = on_grid(_norm(np.log1p(f["bass"].astype(float) * 100)))
    drums_src = next((s for s in evidence["sources"].values() if s["role"] in ("drums", "percussion")), None)
    if drums_src:
        dfe = drums_src["features"]
        drums = np.round(np.interp(g, np.arange(len(dfe["rms"])) * step + drums_src.get("offsetUs", 0) / 1e6,
                                   dfe["intensity"].astype(float)), 3)
        drums_method = f"drums stem {drums_src['id']} intensity"
    else:
        drums = on_grid(_norm(f["density"].astype(float) if "density" in f else f["flux"].astype(float)))
        drums_method = "master transient density"
    brightness = on_grid(_norm(f["centroid"].astype(float)))
    tension = np.zeros(len(g))
    for r in rows:
        if "build" in r["tags"]:
            sel = (g >= r["start"]) & (g < r["end"])
            tension[sel] = np.linspace(0, 1, sel.sum()) ** 1.5 * r["tags"]["build"]
    beat_pulse = np.zeros(len(g))
    down_pulse = np.zeros(len(g))
    for i, b in enumerate(beats):
        k0 = int(b / GRID)
        k = np.arange(k0, min(len(g), k0 + 10))
        beat_pulse[k] = np.maximum(beat_pulse[k], np.exp(-(k - k0) * GRID / 0.12))
        if i in set(down):
            down_pulse[k] = np.maximum(down_pulse[k], np.exp(-(k - k0) * GRID / 0.25))
    channels = {"energy": energy, "bass": bass, "drums": drums, "brightness": brightness,
                "tension": np.round(tension, 3), "beatPulse": np.round(beat_pulse, 3),
                "downbeatPulse": np.round(down_pulse, 3)}
    methods = {"energy": "master smoothed RMS intensity", "bass": "master 65-160 Hz band, log, normalised",
               "drums": drums_method, "brightness": "master spectral centroid, normalised",
               "tension": "build sections, rising ramp", "beatPulse": "120 ms decay after each beat",
               "downbeatPulse": "250 ms decay after each downbeat"}
    for key, values in aligned.items():
        channels[key] = np.round(values,3)
        methods[key] = "aligned stem intensity: " + ", ".join(providers[key])
    for section in rows:
        mask = (g >= section["start"]) & (g < section["end"])
        section["arrangement"] = {key:round(float(vals[mask].mean()),3)
                                  for key,vals in aligned.items() if mask.any()}
        if len(tempi):
            near = (centres >= section["start"]) & (centres < section["end"])
            if near.any():
                section["bpm"] = round(float(np.median(tempi[near])),2)
                section["rhythmicConfidence"] = round(float(np.median(tconf[near])),3)
    if act_v is not None:
        channels["vocalActivity"] = np.round(np.interp(g, act_t, act_v), 3)
        methods["vocalActivity"] = "acoustic vocal events" if timeline else "vocal stem gated RMS"
    if timeline:
        ch = timeline.get("channels") or {}
        f0 = np.asarray([v if v is not None else 0 for v in ch.get("f0", [])], dtype=float)
        if len(f0):
            tt = ch.get("origin", 0) + np.arange(len(f0)) * ch.get("hop", 0.01)
            voiced = f0 > 0
            if voiced.sum() > 20:
                from director_inputs import pitch_curve
                ix = np.minimum(np.searchsorted(tt,g),len(f0)-1)
                channels["vocalPitch"] = np.asarray(pitch_curve(f0[ix],voiced[ix],GRID))
                methods["vocalPitch"] = "YIN F0, local register and isolated octave guard"
        un = np.zeros(len(g))
        for e in timeline.get("events", []):
            if e.get("unlabelled"):
                un[(g >= e["start"]) & (g < e["end"])] = 1.0
        channels["unlabelledVocal"] = un
        methods["unlabelledVocal"] = "acoustic events without a linked word"
    events = [{"kind": "beat", "time": round(float(b), 3)} for b in beats]
    events += [{"kind": "downbeat", "time": round(float(beats[i]), 3)} for i in down]
    for r in rows[1:]:
        kind = ("drop" if "drop" in r["tags"] else "breakdown" if "breakdown" in r["tags"]
                else "lift" if r["energy"] > 0 else "cut")
        events.append({"kind": "transition", "subtype": kind, "time": r["start"], "strength": r["novelty"]})
    events.sort(key=lambda e: e["time"])
    bpm = float(np.median(60 / np.diff(beats))) if len(beats) > 2 else None
    return {"schema": "protoke.music-structure/1", "version": VERSION, "clock": "master seconds",
            "duration": round(duration, 3), "grid": GRID,
            "tempo": {"bpm": round(bpm, 2) if bpm else None,
                      "local": [{"time": round(float(c), 2), "bpm": round(float(t), 2), "confidence": round(float(q), 2)}
                                for c, t, q in zip(centres, tempi, tconf)],
                      "variable": bool(len(tempi) > 2 and np.percentile(tempi, 90) / max(np.percentile(tempi, 10), 1e-9) > 1.08),
                      "method": "windowed onset autocorrelation, DP beat tracking"},
            "meter": {"beatsPerBar": 4, "downbeatConfidence": round(dconf, 2),
                      "method": "bass accent phase at beats (assumes 4)"},
            "sections": rows, "events": events,
            "channels": {k: v.tolist() for k, v in channels.items()}, "methods": methods,
            "provenance": {"evidence": master.get("signature"), "acoustic": bool(timeline),
                           "sources": [{"id":v.get("id",k),"role":v["role"],"offsetUs":v.get("offsetUs",0)}
                                       for k,v in evidence["sources"].items()]}}


def analyse(evidence, timeline_path=None, ffmpeg=None, cache=None):
    """Cached structure for prepared evidence (and the acoustic timeline, if any)."""
    import stem_evidence
    np = _np()
    master = next(s for s in evidence["sources"].values() if s["role"] == "master")
    tl_sig = None
    if timeline_path and Path(timeline_path).is_file():
        tl_sig = stem_evidence.identity(timeline_path)
    stems = sorted((v.get("id",k),v["role"],v.get("offsetUs",0),v.get("signature"))
                   for k,v in evidence["sources"].items())
    key = hashlib.sha256(json.dumps([VERSION,stems,evidence["stepUs"],tl_sig]).encode()).hexdigest()
    root = Path(cache or evidence.get("cache") or ".") / "structure"
    path = root / f"{key}.json"
    if path.is_file():
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            pass
    timeline = json.loads(Path(timeline_path).read_text(encoding="utf-8")) if tl_sig else None
    if timeline is not None and not (isinstance(timeline.get("events"), list) and isinstance(timeline.get("channels"), dict)):
        timeline = None  # not an acoustic performance timeline: analyse without it
    pcm = None
    if ffmpeg:
        try:
            pcm_path, _ = stem_evidence.decoded(master, evidence.get("cache"), ffmpeg)
            pcm = np.memmap(pcm_path, dtype="<f4", mode="r")
        except (OSError, RuntimeError, KeyError):
            pcm = None
    doc = build(evidence, timeline, pcm)
    root.mkdir(parents=True, exist_ok=True)
    import lyric_sync
    lyric_sync.write_json(path,doc)
    return doc
