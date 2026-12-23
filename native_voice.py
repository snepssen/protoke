"""The native voice measurements, when the app bundles them.

`protoke voice` (macos/Sources/ProtokeVoice) hears the voice, the beat and the
acoustic evidence the character follows. Its answers match `face_audio`,
`video_effects.estimate_tempo` and `performance_evidence.Evidence` bit for bit
(scripts/voice_oracle.py). Every function here returns None when the tool is
missing, fails or cannot take the input, and the caller uses Python.
"""
from array import array
from base64 import b64decode
import json
import os
import subprocess
import sys

import native_director

UNSUPPORTED = (AttributeError, KeyError, IndexError, TypeError, ValueError)
CHANNELS = ("level", "f0", "voicing", "high", "low", "flatness", "centroid")


def _unpack(text):
    values = array("d", b64decode(text))
    if sys.byteorder == "big":
        values.byteswap()
    return values.tolist()


def _listen(*arguments, timeout=900):
    """The JSON answer for an audio file, or None."""
    if not native_director.available():
        return None
    try:
        result = subprocess.run([os.environ["PROTOKE_DIRECTOR_CLI"], "voice", *arguments], capture_output=True, timeout=timeout)
        return json.loads(result.stdout) if result.returncode == 0 else None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def _track(answer):
    try:
        levels, strengths = _unpack(answer["levels"]), _unpack(answer["strengths"])
    except UNSUPPORTED:
        return None
    return (levels, strengths) if levels and len(levels) == len(strengths) else None


def measure(audio, isolated):
    """`(levels, strengths)` of `VocalTrack.measure`, or None."""
    return _track(_listen("measure", *(["--isolated"] if isolated else []), os.path.abspath(audio)))


def tempo(audio, seconds):
    """`(bpm, phase, confidence)` of `video_effects.estimate_tempo`, or None."""
    if seconds is None:  # the whole track, which only Python offers
        return None
    answer = _listen("tempo", "--seconds", str(seconds), os.path.abspath(audio), timeout=seconds + 30)
    try:
        return answer["bpm"], answer["phase"], answer["confidence"]
    except UNSUPPORTED:
        return None


def shared(evidence, source):
    """The voice in the musical evidence on the face's clock: `(levels, strengths)`, or None."""
    try:
        # The features are single-precision arrays, which JSON does not take.
        request = {"stepUs": evidence["stepUs"], "offsetUs": source["offsetUs"], "durationUs": evidence["durationUs"],
                   **{key: [float(v) for v in source["features"][key]] for key in ("intensity", "activity")}}
    except UNSUPPORTED:
        return None
    return _track(native_director.run("voice", "shared", request, 60))


def evidence(timeline, mixed, structure):
    """The derived channels of `performance_evidence.Evidence` by attribute name, or None."""
    if not native_director.available():
        return None
    try:
        channels = timeline["channels"]
        request = {"mixed": mixed, "structure": None, "timeline": {
            "schema": timeline["schema"], "sampleRate": timeline["sampleRate"],
            "channels": {key: channels[key] for key in ("origin", "hop", *CHANNELS)},
            "events": [{key: event.get(key) for key in ("start", "end", "detectionConfidence", "articulationOnsets", "unvoiced",
                                                        "linkedWords")} for event in timeline["events"]]}}
        if structure:
            request["structure"] = {
                "grid": structure["grid"], "events": [{"kind": e["kind"], "time": e.get("time")} for e in structure["events"]],
                "tempo": {"local": structure["tempo"]["local"]},
                "sections": [{"start": s["start"], "tags": s["tags"]} for s in structure["sections"]],
                "channels": {key: structure["channels"][key] for key in ("energy", "bass", "drums")}}
        answer = native_director.run("voice", "evidence", request, 60)
        if answer is None:
            return None
        found = {key: _unpack(answer[key]) for key in ("levels", "activity", "attack", "release", "continuity", "light")}
        tags, groove = answer["tags"], answer["groove"]
        found["times"] = [int(v) for v in _unpack(answer["times"])]
        found["noise"] = [v != 0 for v in _unpack(answer["noise"])]
        found["classes"] = [tags[int(v)] for v in _unpack(answer["classes"])]
        if any(len(values) != len(channels["level"]) for values in found.values()):
            return None
        found["_groove"] = groove and (groove["grid"], list(zip(_unpack(groove["phases"]), _unpack(groove["gains"]))))
        return found
    except UNSUPPORTED:
        return None
