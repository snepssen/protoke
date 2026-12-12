"""Portable preset definitions and modulation curve compiler."""
from __future__ import annotations

import math
from pathlib import Path

from stem_evidence import _write, key, smooth

VERSION = 1
PRESETS = ("off", "minimal", "cinematic", "electronic", "industrial", "winter",
           "vocalist", "instrumental", "reduced-motion")
DESTINATIONS = {
    "image": {"x", "y", "scale", "rotation", "glow", "distortion", "blur", "exposure",
              "contrast", "saturation", "hue", "vignette", "light"},
    "particles": {"emission", "opacity", "y", "x", "fall"},
    "visor": {"x", "y", "scale", "rotation", "opacity", "glow"},
    "text": {"x", "y", "scale", "opacity", "glow"},
    "waveform": {"opacity", "glow"},
}
SCALARS = {
    "amount": (1, -8, 8), "inputMin": (0, -30000, 30000), "inputMax": (1, -30000, 30000),
    "outputMin": (0, -8, 8), "outputMax": (1, -8, 8), "offset": (0, -12, 12),
    "attack": (.04, 0, 6), "release": (.22, 0, 12), "hold": (.01, 0, 5),
    "smoothing": (0, 0, 8), "threshold": (0, 0, .999), "deadZone": (0, 0, .999),
    "hysteresis": (0, 0, 1), "slew": (0, 0, 100), "gain": (1, 0, 8),
    "bias": (0, -1, 1), "priority": (0, -100, 100), "minConfidence": (0, 0, 1),
}
COMBINERS = ("add", "multiply", "max", "min", "replace")
RESPONSES = ("linear", "soft", "exponential", "logarithmic", "compressed", "custom")


def number(value, default, low, high):
    if not isinstance(value, (int, float)) or not math.isfinite(value):
        return default
    return min(high, max(low, value))


def sanitise(row):
    if not isinstance(row, dict):
        return None
    target, parameter = row.get("layer"), row.get("parameter")
    if not isinstance(target, str) or not isinstance(parameter, str) or parameter not in DESTINATIONS.get(target, ()):
        return None
    result = {"layer": target, "parameter": parameter}
    result.update({name: number(row.get(name), *spec) for name, spec in SCALARS.items()})
    for name in ("source", "feature", "gateSource", "gateFeature"):
        value = row.get(name, "")
        result[name] = value[:64] if isinstance(value, str) else ""
    if not result["source"] or not result["feature"] or result["inputMin"] >= result["inputMax"]:
        return None
    result["combine"] = row["combine"] if row.get("combine") in COMBINERS else "add"
    result["response"] = row["response"] if row.get("response") in RESPONSES else "linear"
    for field in ("invert", "gateInvert", "signed"):
        result[field] = row.get(field) is True
    result["enabled"] = row.get("enabled") is not False
    points = row.get("curve")
    if isinstance(points, list):
        result["curve"] = [[number(p[0], 0, 0, 1), number(p[1], 0, 0, 1)]
                           for p in points[:24] if isinstance(p, list) and len(p) == 2]
    return result


def route(source, feature, layer, parameter, amount, **values):
    return {"source": source, "feature": feature, "layer": layer, "parameter": parameter,
            "amount": amount, **values}


def preset_routes(preset):
    bass = route("bass", "intensity", "image", "distortion", .48, attack=.18, release=.5)
    drum = route("drums", "event:transient", "image", "scale", .045, attack=.025,
                 release=.17, response="soft", gateSource="vocals", gateFeature="activity",
                 gateInvert=True)
    sparkle = route("percussion", "event:high-impact", "particles", "emission", .58,
                    attack=.02, release=.4)
    warm = route("instrument", "centroid", "image", "hue", .26, inputMin=180, inputMax=3800,
                 attack=.7, release=1.5)
    lyric = route("vocals", "intensity", "text", "glow", .55, attack=.28, release=.43)
    eye = route("vocals", "activity", "visor", "glow", .85, attack=.10)
    anticipation = route("bass", "event:bass-impact", "image", "scale", .043,
                         offset=-.36, attack=.18, release=.5)
    return {
        "minimal": [route("master", "intensity", "image", "exposure", .04, attack=.40), lyric],
        "cinematic": [anticipation, warm, lyric, route("master", "activity", "particles", "opacity", .12),
                      route("vocals", "event:vocal-entrance", "image", "light", .27, offset=-.22, attack=.18)],
        "electronic": [drum, bass, sparkle, warm, eye, lyric,
                       route("drums", "event:transient", "image", "rotation", .034, signed=True, release=.16),
                       route("master", "density", "particles", "opacity", .22, inputMax=7)],
        "industrial": [drum, bass, {**sparkle, "amount": .38},
                       route("drums", "event:transient", "image", "contrast", .21, release=.18)],
        "winter": [warm, {**sparkle, "amount": .31}, lyric,
                   route("master", "intensity", "image", "light", .18, attack=.35)],
        "vocalist": [eye, lyric,
                     route("vocals", "event:vocal-entrance", "visor", "y", -.028, offset=-.14, attack=.11),
                     route("vocals", "intensity", "image", "light", .18, attack=.45)],
        "instrumental": [anticipation, drum, warm, sparkle, bass],
        "reduced-motion": [
            route("master", "intensity", "image", "light", .11, attack=.85, release=1.6),
            route("instrument", "centroid", "image", "hue", .10, inputMin=180, inputMax=3800,
                  attack=.9, release=1.8)],
    }.get(preset, [])


def source_for(evidence, source):
    sources = evidence["sources"]
    if source in sources:
        return sources[source]
    related = {"vocals": ("backing-vocals",), "percussion": ("drums",),
               "instrument": ("piano", "guitar", "keyboards", "synth", "strings", "brass", "accompaniment")}
    for role in (source, *related.get(source, ())):
        for item in sources.values():
            if item["role"] == role:
                return item
    if source in {"drums", "bass", "percussion", "instrument"}:
        return next((item for item in sources.values() if item["role"] == "accompaniment"), sources["master"])
    return None


def signal(evidence, source, field, times):
    import numpy as np
    step = evidence["stepUs"]
    return np.interp(times, np.arange(len(source["features"][field])) * step + source["offsetUs"],
                     source["features"][field], left=0, right=0)


def build_curve(evidence, source, row):
    import numpy as np
    feature = row["feature"]
    step = evidence["stepUs"]
    length = max(2, 1 + math.ceil(evidence["durationUs"] / step))
    times = np.arange(length) * step
    origin = times - round(row["offset"] * 1e6)
    if feature.startswith("event:"):
        values = np.zeros(length, dtype=np.float32)
        hold = max(1, math.ceil(row["hold"] * 1e6 / step))
        for event in source["events"]:
            if event["kind"] != feature[6:] or event["confidence"] < row["minConfidence"]:
                continue
            index = round((event["time"] + row["offset"] * 1e6) / step)
            if index < length and index + hold > 0:
                values[max(0, index):index + hold] = np.maximum(
                    values[max(0, index):index + hold], event["strength"])
    else:
        values = signal(evidence, source, feature, origin)
    values = np.clip((values - row["inputMin"]) / (row["inputMax"] - row["inputMin"]), 0, 1)
    if row["invert"]:
        values = 1 - values
    threshold = max(row["threshold"], row["deadZone"])
    if row["hysteresis"]:
        active = False
        for i, sample in enumerate(values):
            active = sample > (max(0, threshold - row["hysteresis"]) if active else threshold)
            if not active:
                values[i] = 0
    else:
        values = np.maximum(0, (values - threshold) / (1 - threshold))
    values = np.clip(values * row["gain"] + row["bias"], 0, 1)
    match row["response"]:
        case "soft":
            values = values ** 2 * (3 - 2 * values)
        case "exponential":
            values = values ** 2
        case "logarithmic":
            values = np.log1p(9 * values) / math.log(10)
        case "compressed":
            values = np.sqrt(values)
        case "custom":
            points = sorted(dict([(0, 0), (1, 1), *map(tuple, row.get("curve", []))]).items())
            values = np.interp(values, *zip(*points))
    if row["signed"]:
        values *= np.sign(np.sin(times * 1e-6 * 15 + .7))
    if row["gateSource"]:
        gate = source_for(evidence, row["gateSource"])
        if gate and row["gateFeature"] in gate["features"]:
            scale = np.clip(signal(evidence, gate, row["gateFeature"], times), 0, 1)
            values *= (1 - .8 * scale) if row["gateInvert"] else scale
    if row["attack"] or row["release"]:
        values = smooth(values, step / 1e6, row["attack"], row["release"])
    if row["smoothing"]:
        values = smooth(values, step / 1e6, row["smoothing"], row["smoothing"])
    if row["slew"]:
        limit = step / 1e6 * row["slew"]
        for i in range(1, len(values)):
            values[i] = max(values[i-1] - limit, min(values[i-1] + limit, values[i]))
    return row["outputMin"] + values * (row["outputMax"] - row["outputMin"])


def points(values, step):
    # Drop points whose omission keeps the interpolation within 0.002. Using an
    # interval of possible slopes preserves narrow impulses and quiet plateaux.
    y = float(values[0])
    result = [{"time": 0, "value": round(y, 5)}]
    start, low, high = 0, float("-inf"), float("inf")
    tolerance = .0018
    for end in range(1, len(values)):
        value = float(values[end])
        slope_low, slope_high = (value - y - tolerance) / (end - start), (value - y + tolerance) / (end - start)
        if max(low, slope_low) > min(high, slope_high):
            y += (low + high) / 2 * (end - 1 - start)
            result.append({"time": (end - 1) * step, "value": round(y, 5)})
            start, low, high = end - 1, float("-inf"), float("inf")
        low = max(low, (value - y - tolerance) / (end - start))
        high = min(high, (value - y + tolerance) / (end - start))
    length = len(values) - 1 - start
    y += min(high, max(low, (float(values[-1]) - y) / length)) * length
    result.append({"time": (len(values)-1)*step, "value": round(y, 5)})
    return result


def compile_routes(evidence, settings):
    import numpy as np
    raw = settings.get("automationRoutes")
    if not isinstance(raw, list):
        raw = preset_routes(settings.get("automationPreset"))
    signals, routes, unavailable = [], {}, []
    for index, row in enumerate(raw[:48]):
        row = sanitise(row)
        if not row or not row["enabled"]:
            continue
        source = source_for(evidence, row["source"])
        field = row["feature"]
        if source and source["role"] in {"master", "accompaniment"} and row["source"] == "bass" and field == "intensity":
            row = {**row, "feature": "bass", "inputMax": .12, "amount": row["amount"] * .65}
            field = "bass"
        if not source or (field not in source["features"] and not field.startswith("event:")):
            unavailable.append(f"{row['source']} · {field}")
            continue
        gate = source_for(evidence, row["gateSource"])
        signature = key([VERSION, source["signature"], gate["signature"] if gate else None, row])
        cache = Path(evidence["cache"]) / "curves" / (signature + ".npy")
        try:
            values = np.load(cache, allow_pickle=False)
            if values.ndim != 1 or len(values) != max(2, 1 + math.ceil(evidence["durationUs"] / evidence["stepUs"])) or not np.isfinite(values).all():
                raise ValueError("Invalid cached curve")
        except (OSError, EOFError, ValueError):
            values = build_curve(evidence, source, row).astype("<f4")
            _write(cache, lambda handle: np.save(handle, values, allow_pickle=False))
        name = f"route-{index}"
        signals.append({"id": name, "stem": source["role"], "stemID": source["id"], "feature": field,
                        "values": points(values, evidence["stepUs"])})
        routes.setdefault(row["layer"], []).append({
            "signal": name, "parameter": row["parameter"], "combine": row["combine"],
            "amount": row["amount"], "priority": int(row["priority"]), "automated": True})
    return signals, routes, unavailable


def inspect_curve(evidence, row):
    import numpy as np
    source = source_for(evidence, row["source"])
    field = row["feature"]
    if not source or (field not in source["features"] and not field.startswith("event:")):
        raise ValueError("That source or feature is unavailable for this song.")
    curve = build_curve(evidence, source, row)
    step = evidence["stepUs"]
    indexes = np.linspace(0, len(curve) - 1, min(160, len(curve)), dtype=int)
    raw = None
    if field in source["features"]:
        raw = signal(evidence, source, field, indexes * step)
    events = [event for event in source["events"] if not field.startswith("event:") or event["kind"] == field[6:]]
    return {"source": source["id"], "duration": evidence["durationUs"],
            "raw": [float(x) for x in raw] if raw is not None else [],
            "processed": [float(x) for x in curve[indexes]], "events": events[:240]}
