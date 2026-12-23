"""Read-only input and portable scene snapshot for the visual director."""

from bisect import bisect_right
from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path


SCHEMA = "protoke.director-input/1"
SNAPSHOT = "protoke.director-snapshot/1"
PLAN = "protoke.scene-plan/2"
DEFAULT_PROFILE = "cinematic"
PROFILES = {
    "precision": ("low", "low", "simple"),
    "gentle": ("low", "moderate", "lovely"),
    "cinematic": ("moderate", "high", "elegant"),
    "electronic": ("high", "high", "wild"),
    "party": ("maximum", "high", "wild"),
}
LOCKS = ("palette", "layout", "character")
PITCH = ("off", "subtle", "expressive")
ART = ("protect", "depth", "static")


def identity(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()).hexdigest()


def native_pitch(native, structure):
    """Use lead F0 on the master grid, with an octave guard and local register."""
    import numpy as np

    if native.get("lane") != "lead" or not native.get("trajectory"):
        return None
    rate = native["rate"]
    positions = np.asarray([v["sample"] / rate for v in native["trajectory"]], dtype=float)
    raw = np.asarray([v.get("pitchHz") or 0 for v in native["trajectory"]], dtype=float)
    strengths = np.asarray([v.get("pitchStrength") or 0 for v in native["trajectory"]])
    grid = structure["grid"]
    times = np.arange(len(structure["channels"]["energy"])) * grid
    after = np.minimum(np.searchsorted(positions, times), len(positions) - 1)
    before = np.maximum(after - 1, 0)
    ix = np.where(abs(positions[before] - times) < abs(positions[after] - times), before, after)
    observed = abs(positions[ix] - times) <= max(.035, grid)
    voiced = observed & (strengths[ix] >= .58) & (raw[ix] >= 55) & (raw[ix] <= 1500)
    if voiced.sum() < 12:
        return None
    p = pitch_curve(raw[ix], voiced, grid)
    renewal = np.asarray([v.get("renewal") or 0 for v in native["trajectory"]])
    noise = np.asarray([v.get("frication") or 0 for v in native["trajectory"]])
    level = np.asarray([v.get("relativeLevelDB", -90) for v in native["trajectory"]])
    native_voice = (observed & (voiced | (noise[ix] >= .78)) & (level[ix] > -43)).astype(float)
    native_pulse = np.where(native_voice > 0, np.maximum(0, renewal[ix] - .44), 0)
    return dict(vocalPitch=p, vocalActivity=native_voice.tolist(), nativeRenewal=native_pulse.tolist(),
                nativeFrication=np.where(native_voice > 0, noise[ix], 0).tolist())


def pitch_curve(raw, voiced, grid):
    import numpy as np

    notes = 12 * np.log2(np.maximum(1, raw) / 110)
    notes[~voiced] = np.nan
    radius = max(2, round(.18 / grid))
    for i in np.flatnonzero(voiced):
        flank = notes[max(0, i-radius):i+radius+1]
        valid = flank[np.isfinite(flank)]
        if len(valid) >= 3:
            delta = notes[i] - np.median(valid)
            # Guard isolated octave-like steps. Genuine lasting register
            # changes establish their own local reference.
            if 10.4 < abs(delta) < 14:
                notes[i] -= math.copysign(12, delta)
    broad = np.nanmedian(notes)
    window = max(2, round(2.4 / grid))
    smooth = 0.
    out = []
    for i, x in enumerate(notes):
        local = notes[max(0, i-window):i+window+1]
        samples = local[np.isfinite(local)]
        register = .76 * np.median(samples) + .24 * broad if len(samples) >= 4 else broad
        target = float(np.clip((x-register)/7.0, -1, 1)) if np.isfinite(x) else 0.
        smooth += (target-smooth)*(1-math.exp(-grid/(.16 if np.isfinite(x) else .28)))
        out.append(round(smooth, 4))
    return out


def _phrases(words, duration):
    from lyrics_engine import group_lines

    timed = [w for w in words if w.get("timing_reliable", True) and w.get("start") is not None
             and 0 <= w["start"] < w["end"] <= duration+.001]
    if not timed:
        return []
    return [dict(start=round(line["start"], 4), end=round(line["end"], 4),
                 density=round(len(line["words"])/max(.18, line["end"]-line["start"]), 2),
                 hold=round(max(w["end"]-w["start"] for w in line["words"]), 3))
            for line in group_lines(timed, max_chars=36, max_words=9, gap_break=.46)]


@dataclass(frozen=True)
class Inputs:
    structure: dict
    words: tuple
    artwork: dict | None
    character: dict
    identity: dict
    phrases: tuple
    acoustic: bool

    @classmethod
    def from_analysis(cls, structure, words, artwork=None, character=None, native=None, identity_data=None):
        words = tuple(words)
        native = native or {}
        channels = dict(structure["channels"])
        methods = dict(structure.get("methods", {}))
        enhanced = native_pitch(native, structure)
        phrases = _phrases(words, structure["duration"])
        if enhanced:
            from numpy import arange, asarray, clip, maximum, zeros
            occupancy = zeros(len(channels["energy"]))
            t = arange(len(occupancy)) * structure["grid"]
            for row in phrases:
                occupancy[(t >= row["start"]-.075) & (t <= row["end"]+.075)] = 1.
            masks = asarray(enhanced["vocalActivity"]) * (1-occupancy)
            if channels.get("unlabelledVocal") is not None:
                masks = maximum(masks, channels["unlabelledVocal"])
            channels.update(enhanced, unlabelledVocal=clip(masks,0,1).tolist())
            methods["vocalPitch"] = "qualified lead F0, local register and isolated octave guard"
            methods["unlabelledVocal"] = "lead activity outside timed phrases; identity unresolved"
        if not enhanced and "unlabelledVocal" not in channels and "vocalActivity" in channels and not phrases:
            channels["unlabelledVocal"] = list(channels["vocalActivity"])
            methods["unlabelledVocal"] = "aligned vocal stem activity; identity unresolved"
        structure = {**structure, "channels": channels, "methods": methods}
        return cls(structure,words,artwork,character or {},identity_data or {},tuple(phrases),
                   bool(enhanced or "unlabelledVocal" in channels or structure.get("provenance", {}).get("acoustic")))

    def metadata(self):
        return dict(schema=SCHEMA, clock="master microseconds at render boundary", keys=self.identity,
                    stems=self.structure.get("provenance", {}).get("sources", []),
                    pitch=self.structure.get("methods", {}).get("vocalPitch"), phrases=len(self.phrases),
                    analysisSHA256=identity(self.structure))


def snapshot(inputs, plan, key):
    return dict(schema=SNAPSHOT, plan=plan, structure=inputs.structure, key=key)


def valid_snapshot(data, key):
    if not isinstance(data, dict) or data.get("schema") != SNAPSHOT or data.get("key") != key:
        return False
    plan, structure = data.get("plan"), data.get("structure")
    if not isinstance(plan, dict) or plan.get("schema") != PLAN or not isinstance(structure, dict):
        return False
    scenes, channels = plan.get("scenes"), structure.get("channels")
    if not isinstance(scenes,list) or not 1<=len(scenes)<=512 or not isinstance(channels,dict):
        return False
    try:
        sizes = {len(a) for a in channels.values()}
        return len(sizes) == 1 and 0 < next(iter(sizes)) <= 900_000 and "energy" in channels and all(
            isinstance(s,dict) and s["start"] < s["end"] for s in scenes)
    except (TypeError, KeyError, ValueError):
        return False


def read_snapshot(path):
    try:
        if path and Path(path).is_file() and Path(path).stat().st_size <= 16_000_000:
            return json.loads(Path(path).read_bytes())
    except (OSError, ValueError):
        pass
    return {}


def character_intent(plan, time):
    scenes = plan.get("scenes", [])
    if not scenes or not scenes[0].get("character"):
        return None
    index = bisect_right(scenes, time, key=lambda s:s["start"])-1
    s = scenes[max(0,index)]
    base = s["character"]
    if index > 0 and time < s["start"]+1.2:
        t = min(1.,max(0.,(time-s["start"])/1.2))
        t = t*t*(3-2*t)
        old = scenes[index-1]["character"]
        return {k:old[k]+(v-old[k])*t for k,v in base.items()}
    return base
