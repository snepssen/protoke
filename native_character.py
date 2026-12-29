"""The native character compiler, when the app bundles it.

`protoke character visor` (macos/Sources/ProtokeCharacter) builds a song's
poses and the curved visor's LED track; `protoke character flat` builds the
flat face's timed drawings. Both match `face_performance`, `face_visor` and
`face_render` byte for byte on the recorded oracle
(scripts/character_oracle.py). Every function here returns None when the tool
is missing, fails or cannot take the input, and the caller uses Python, so a
missing or broken tool never blocks a preview or an export.
"""
from array import array
from base64 import b64decode, b64encode
import json
import math
import sys

import face_expression
import face_matrix
import face_performance
import face_render
import native_director

#: Doubles per pose; ProtokeCharacter/VisorMotion.swift lists them.
FIELDS = 19
SCHEMA = b'{"schema": "protoke.visor/1", '
#: What a request can raise when the inputs hold something it cannot carry.
UNSUPPORTED = (AttributeError, KeyError, IndexError, TypeError, ValueError, OverflowError)


def pack(values):
    """Doubles as base64 little-endian bytes. Raises on anything but numbers."""
    data = array("d", values)
    if sys.byteorder == "big":
        data.byteswap()
    return b64encode(data.tobytes()).decode("ascii")


def unpack(text):
    """The rows of packed poses."""
    values = array("d", b64decode(text))
    if sys.byteorder == "big":
        values.byteswap()
    return [tuple(values[i:i + FIELDS]) for i in range(0, len(values), FIELDS)]


def face_row(rest):
    return {"eye": rest.eye.values(), "mouth": rest.mouth.values(), "sharpness": rest.sharpness}


def word_row(word):
    """The parts of a word the mouth uses, with its flags resolved."""
    phones = word.get("acousticPhones") or []
    follow = not word.get("manual") and word.get("timingStatus") not in ("manuallyLocked", "manuallyVerified")
    authored = [(v["start"], v["end"], v["shape"]) for v in word.get("visemes", [])
                if isinstance(v, dict) and isinstance(v.get("shape"), str) and
                type(v.get("start")) in (float, int) and type(v.get("end")) in (float, int)]
    return {"text": word.get("text", ""), "start": word["start"], "end": word["end"],
            "reliable": bool(word.get("timing_reliable", True)),
            "untimed": bool(word.get("manualUntimed") or word.get("status") == "deliberatelyUntimed"),
            "locked": bool(face_performance.locked(word)), "measured": bool(phones),
            "phones": [(p["start"], p["end"], p["symbol"]) for p in phones] if follow else [], "visemes": authored}


def vocals_row(vocals):
    if vocals is None:
        return None
    row = {"levels": pack(vocals.levels), "strengths": pack(vocals.strengths),
           "frameRate": vocals.frame_rate, "threshold": vocals.threshold, "evidence": None}
    if hasattr(vocals, "timeline"):
        channels = vocals.timeline["channels"]
        tags = sorted(set(vocals.classes))
        number = {tag: i for i, tag in enumerate(tags)}
        groove = vocals._groove
        row["evidence"] = {
            "rate": vocals.rate, "duration": vocals.timeline.get("duration", 0), "includeGaps": bool(vocals.include_gaps),
            "times": pack(vocals.times), "f0": pack(channels["f0"]), "voicing": pack(channels["voicing"]),
            "centroid": pack(channels["centroid"]), "continuity": pack(vocals.continuity), "attack": pack(vocals.attack),
            "release": pack(vocals.release), "light": pack(vocals.light),
            "classes": pack(number[tag] for tag in vocals.classes), "tags": tags,
            "groove": groove and {"grid": groove[0], "phases": pack(p for p, _ in groove[1]), "gains": pack(g for _, g in groove[1])}}
    return row


def _observation(row, lead):
    def value(key):
        return float(row[key]) if key in row else math.nan
    return (row["sample"], row.get("pitchHz") or 0., value("continuity"), value("frication"), bool(row.get("voiced")),
            row["relativeLevelDB"] if lead else 0., value("pitchStrength"), value("upwardShape"), value("downwardShape"),
            value("renewal"))


def cues_row(cues):
    music, lead = cues.music, cues.native.get("lane") == "lead"
    bands = (music.bands or []) if music else []
    if any(len(row) < 4 for row in bands):
        raise ValueError("The bands are incomplete.")
    return {
        "rate": cues.rate, "step": cues.step, "vocals": vocals_row(cues.vocals),
        "music": music and {"waveform": pack(music.waveform), "bands": pack(v for row in bands for v in row[:4]), "origin": music.origin},
        "native": {"lead": lead, "trajectory": pack(v for row in cues.trace for v in _observation(row, lead)),
                   "onsets": pack(cues.onsets), "releases": pack(cues.releases)} if cues.trace else None,
        "stems": [{"intensity": pack(stem["features"]["intensity"]), "offset": stem.get("offsetUs", 0)}
                  for stem in cues.stems if len(stem["features"].get("intensity", ()))]}


def performance_row(words, duration, settings, cues, tempo, projection=None, intent=None):
    """The inputs of `face_performance.Performance`, with settings resolved."""
    number, config = face_performance.number, face_performance.controls(settings)
    bpm, phase, confidence = tempo
    scenes = (intent or {}).get("scenes") or []
    if not scenes or not scenes[0].get("character"):
        scenes = None
    return {
        "duration": duration, "sampleRate": cues.rate, "words": [word_row(word) for word in words],
        "controls": {key: config[key] for key in ("expression", "head", "rhythm", "glow", "articulation", "eyes", "brightnessMin",
                                                  "brightnessMax", "reduceMotion", "reduceFlashing", "hue", "interpretations")},
        "seed": int(number(settings.get("visorSeed"), 1729, 0, 2**31 - 1)),
        "blink": number(settings.get("faceBlink"), 5., 2., 14.), "motion": number(settings.get("faceMotion"), 1., 0., 2.),
        "vocalMouth": bool(settings.get("faceVocals", True)),
        "tempo": {"bpm": number(bpm, 100., 40., 240.), "phase": phase, "confidence": confidence},
        "projection": projection and {
            "rate": projection["masterRate"],
            "words": [{"text": w["text"], "start": w["startSample"], "end": w["endSample"],
                       "cuts": [p["startSample"] for p in face_performance.mouth_parts(projection, w)[1:]]} for w in projection["words"]]},
        "scenes": scenes and [dict(start=s["start"], **{k: s["character"][k] for k in ("movement", "gaze", "light")}) for s in scenes],
        "cues": cues_row(cues)}


def visor_request(resting, settings, performance):
    return {"rest": face_row(resting), "sampleRate": performance["sampleRate"], "performance": performance,
            "columns": int(face_performance.number(settings.get("faceColumns"), face_matrix.DEFAULT_COLUMNS, 20, 160))}


def flat_request(resting, words, duration, performance=None, vocals=None, style=face_render.SOLID, motion=1.,
                 columns=face_matrix.DEFAULT_COLUMNS, tempo=None, beat_phase=0., beat_confidence=1., blink_every=5.,
                 blink_seed=20260906, reduced=False, manual_tempo=False, step_rate=face_render.DEFAULT_STEP_RATE):
    """The inputs of `face_render.face_motion`, except the drawing scale."""
    return {"rest": face_row(resting), "performance": performance, "flat": {
        "duration": duration, "stepRate": step_rate, "motion": motion, "blink": blink_every, "tempo": tempo or 100.,
        "phase": beat_phase or 0., "confidence": beat_confidence, "seed": blink_seed, "columns": columns,
        "matrix": style == face_render.MATRIX, "reduced": bool(reduced), "manualTempo": bool(manual_tempo),
        # A performance decides every pose, so the song itself is not needed twice.
        "words": [] if performance else [word_row(word) for word in words],
        "vocals": None if performance else vocals_row(vocals)}}


class Track:
    """A compiled visor track, kept as the JSON text the tool wrote."""

    def __init__(self, text):
        self.text = text

    def with_header(self, header):
        """The complete track document: what `json.dump` writes for `{**motion, **header}`."""
        return self.text[:-1] + ", " + json.dumps(header, ensure_ascii=False)[1:]


class Performer:
    """What the studio reads from a performance whose poses stay native."""

    def __init__(self, duration, settings, track):
        self.config = face_performance.controls(settings)
        self.count = math.ceil(duration * face_performance.FPS) + 1
        self.visor_motion = track

    def summary(self):
        return f"Visor 2.0 · {self.count} clocked poses"


def visor(resting, words, duration, settings, cues, tempo, projection=None, intent=None, timeout=60):
    """`(Track, performance inputs)` for the curved visor, or None."""
    if not native_director.available():
        return None
    try:
        performance = performance_row(words, duration, settings, cues, tempo, projection, intent)
        answer = native_director.run_raw("character", "visor", visor_request(resting, settings, performance), timeout)
        if answer is None or not answer.startswith(SCHEMA) or not answer.endswith(b"]}"):
            return None
        return Track(answer.decode("ascii")), performance
    except UNSUPPORTED:
        return None


def performance_inputs(words, duration, settings, cues, tempo, projection=None, intent=None):
    """`performance_row`, or None when the tool cannot be used."""
    if not native_director.available():
        return None
    try:
        return performance_row(words, duration, settings, cues, tempo, projection, intent)
    except UNSUPPORTED:
        return None


class FlatMotion(face_render.FaceMotion):
    """A flat face whose drawings come from the tool, one set per size.

    ``python`` builds the same `face_render.FaceMotion` in Python, for a size
    the tool then fails to draw.
    """

    def __init__(self, request, lit, performance, python, timeout=60):
        super().__init__([], lit, performance)
        self.request, self.python, self.timeout = request, python, timeout

    def drawn(self, unit_scale):
        if unit_scale not in self.drawings and not self._draw(unit_scale):
            motion = self.python()
            self.segments, self.drawings = motion.segments, {unit_scale: motion.drawn(unit_scale)}
        return self.drawings[unit_scale]

    def _draw(self, unit_scale):
        answer = native_director.run(
            "character", "flat", {**self.request, "flat": {**self.request["flat"], "scale": unit_scale}}, self.timeout)
        try:
            drawings = answer["drawings"]
            segments = [(s[0], s[1], None, s[8], tuple(s[2:5]), tuple(s[5:8])) for s in answer["segments"]]
            drawn = [drawings[s[9]] for s in answer["segments"]]
        except UNSUPPORTED:
            return False
        self.segments, self.drawings = segments, {unit_scale: drawn}
        return True


def flat(resting, words, duration, unit_scale, python, performance=None, performer=None, vocals=None, **options):
    """A `FlatMotion` drawn at ``unit_scale``, or None."""
    if not native_director.available():
        return None
    try:
        request = flat_request(resting, words, duration, performance, vocals, **options)
    except UNSUPPORTED:
        return None
    lit = bool(performance or hasattr(vocals, "mouth_for") and not options.get("reduced"))
    performer = performer or face_expression.EyePerformance(duration, seed=request["flat"]["seed"], blink_every=request["flat"]["blink"])
    motion = FlatMotion(request, lit, performer, python)
    return motion if motion._draw(unit_scale) else None
