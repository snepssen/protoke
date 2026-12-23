"""A sample-clock view of cached V2 observations and editable performance occurrences.

This module never decodes media, loads model weights, edits words or persists a
copy of a user's lyrics. The source documents still own their respective data.
"""

from bisect import bisect_right
import math
from face_audio import VocalTrack
from face_shapes import Mouth, VISEMES
import implementations
import native_voice

SCHEMA = "protoke.evidence/1"


def _clip(v):
    return min(1.0, max(0.0, v))


def _span(row, rate):
    return [round(row[k] * rate) for k in ("start", "end")]


def occurrence(word, rate, index):
    manual = word.get("manual") or word.get("timingStatus", word.get("status")) in (
        "manuallyLocked",
        "manuallyVerified",
        "deliberatelyUntimed",
    )
    timed = (
        word.get("start") is not None
        and word.get("end") is not None
        and word.get("timing_reliable", True)
    )
    result = dict(
        id=word.get("occurrenceID", str(index)),
        references=word.get("sourceWordIDs", []),
        performed=word.get("text", ""),
        span=_span(word, rate) if timed else None,
        kind=word.get("kind", "unknown"),
        manual=bool(manual),
        onset=word.get("onsetSource"),
        offset=word.get("offsetSource"),
    )
    for src, key, field in [
        ("supportedSyllables", "syllables", "text"),
        ("acousticPhones", "phones", "symbol"),
        ("supportedGroups", "groups", "text"),
    ]:
        result[key] = [
            dict(span=_span(item, rate), label=item[field], source=src)
            for item in word.get(src, [])
            if timed and not manual and word["start"] <= item["start"] < item["end"] <= word["end"]
        ]
    return result


def presentation_units(word):
    """Promote only complete measured groups explicitly approved by the editor.
    Native syllable support stays intact. A partial set cannot subdivide a word.
    """
    if (
        word.get("manual")
        or not word.get("timing_reliable", True)
        or word.get("timingStatus", word.get("status"))
        in ("manuallyLocked", "manuallyVerified", "deliberatelyUntimed")
    ):
        return [], "word"
    groups = word.get("supportedGroups", [])
    if (
        groups
        and "".join(g.get("text", "") for g in groups) == word["text"]
        and all(
            g.get("verified") is True
            and g.get("source") == "manual"
            and word["start"] <= g["start"] < g["end"] <= word["end"]
            for g in groups
        )
        and all(a["end"] <= b["start"] for a, b in zip(groups, groups[1:]))
    ):
        return groups, "group"
    items = word.get("supportedSyllables", [])
    return (items, "syllable") if items else ([], "word")


class Evidence(VocalTrack):
    """A read-only projection of continuous channels plus independent event lanes."""

    def __init__(self, timeline, sources, structure=None, include_gaps=True, native=True):
        self.rate = timeline["sampleRate"]
        self.timeline = timeline
        self.sources = sources
        self.structure = structure
        self.include_gaps = include_gaps
        ch = timeline["channels"]
        self.origin = ch["origin"]
        hop = ch["hop"]
        mixed = not any(s.get("role") == "vocals" for s in sources)
        measured = native_voice.evidence(timeline, mixed, structure) if native else None
        implementations.choose("Voice measurement", measured)
        if measured:
            vars(self).update(measured)
        else:
            self._measure(ch, hop, mixed)
        super().__init__(self.levels, self.activity, 1 / hop, threshold=0.36)
        if not measured:
            self._groove = None
            if structure:
                self._prepare_groove(structure)

    def _measure(self, ch, hop, mixed):
        """The Python reference for `protoke voice evidence`."""
        timeline = self.timeline
        self.times = [round((self.origin + i * hop) * self.rate) for i in range(len(ch["level"]))]
        self.activity = [0.0] * len(self.times)
        self.attack = [0.0] * len(self.times)
        self.release = [0.0] * len(self.times)
        self.noise = [False] * len(self.times)
        for event in timeline["events"]:
            lo, hi = self._indices(event["start"], event["end"])
            confidence = _clip(event["detectionConfidence"])
            if mixed and not event.get("linkedWords") and confidence < 0.8:
                continue
            for i in range(lo, hi):
                self.activity[i] = max(self.activity[i], confidence)
            for onset in [event["start"], *event["articulationOnsets"]]:
                j = self._index(onset)
                if 0 <= j < len(self.times):
                    self.attack[j] = max(self.attack[j], confidence)
            if hi > lo:
                self.release[hi - 1] = max(self.release[hi - 1], confidence)
            for region in event["unvoiced"]:
                a, b = self._indices(region["start"], region["end"])
                for i in range(max(a, lo), min(b, hi)):
                    self.noise[i] = True
        peak = sorted(ch["level"])[int(0.95 * len(self.times))]
        self.levels = levels = [_clip((v - peak + 36) / 36) for v in ch["level"]]
        self.light = []
        self.classes = []
        self.continuity = []
        light = 0.72
        impulse = 0.0
        for i, v in enumerate(levels):
            hz = ch["f0"][i]
            voiced = hz > 0 and ch["voicing"][i] > 0.55
            j = max(0, i - round(0.04 / hop))
            shape = abs(ch["centroid"][i] - ch["centroid"][j])
            continuity = (
                _clip(1 - shape / 1800 - abs(ch["level"][i] - ch["level"][j]) / 18)
                if voiced
                else 0.0
            )
            self.continuity.append(continuity)
            frication = (self.noise[i] or not voiced) and ch["high"][i] > ch["low"][i] - 4
            if self.activity[i] < 0.36:
                tag = "unknown"
            elif frication:
                tag = "frication"
            elif (
                voiced
                and hz > 800
                and ch["flatness"][i] < -29
                and abs(ch["centroid"][i] - hz) < 220
            ):
                tag = "narrow tone"
            elif voiced and ch["centroid"][i] < 440 and ch["high"][i] < ch["low"][i] - 24:
                tag = "low resonance"
            elif voiced:
                tag = "voiced"
            else:
                tag = "unvoiced"
            self.classes.append(tag)
            impulse = max(self.attack[i], impulse * math.exp(-hop / 0.055))
            target = 0.69 + self.activity[i] * (
                0.18 * v + 0.09 * impulse + 0.025 * continuity - 0.035 * self.release[i]
            )
            light += (target - light) * (1 - math.exp(-hop / (0.034 if target > light else 0.14)))
            self.light.append(min(0.96, max(0.65, light)))

    def _index(self, time):
        return bisect_right(self.times, round(time * self.rate)) - 1

    def _indices(self, a, b):
        from bisect import bisect_left

        return bisect_left(self.times, round(a * self.rate)), bisect_left(
            self.times, round(b * self.rate)
        )

    def segments(self, start, end, minimum_seconds=0.35):
        if not self.include_gaps:
            return []
        # Evaluate on the master grid. Never recreate frames by integrating a rounded hop.
        spans = []
        lo, hi = self._indices(start, end)
        run = None
        for i in range(lo, hi + 1):
            if i < hi and self.activity[i] >= self.threshold:
                if run is None:
                    run = self.times[i] / self.rate
            elif run is not None:
                stop = (
                    self.times[i] / self.rate if i < len(self.times) else self.timeline["duration"]
                )
                if spans and run - spans[-1][1] < 0.14:
                    spans[-1] = (spans[-1][0], stop)
                else:
                    spans.append((max(start, run), min(stop, end)))
                run = None
        return [(a, b) for a, b in spans if b - a >= min(0.12, minimum_seconds)]

    def inflect(self, time, base):
        """Keep a lyric vowel's identity through a sustained pitch change."""
        i = self._index(time)
        if i < 0 or i >= len(self.classes) or self.classes[i] != "voiced":
            return base
        ch = self.timeline["channels"]
        j = max(0, i - round(0.08 * self.frame_rate))
        a, b = ch["f0"][j], ch["f0"][i]
        if a <= 0 or ch["voicing"][j] < 0.55:
            return base
        bend = max(-0.05, min(0.05, math.log2(b / a) * 0.1))
        resonance = max(-0.035, min(0.035, (ch["centroid"][i] - ch["centroid"][j]) / 25000))
        return Mouth(
            base.width,
            _clip(base.aperture + bend),
            base.curve + resonance,
            base.skew,
            base.jag,
            base.weight,
        )

    def mouth_for(self, time):
        i = max(0, min(self._index(time), len(self.times) - 1))
        tag = self.classes[i]
        if tag == "frication":
            return VISEMES["ff"]
        if tag == "narrow tone":
            return Mouth(0.33, 0.41, 0.13)
        if tag == "low resonance":
            return Mouth(0.76, 0.06, 0.36)
        if tag == "voiced":
            # Small contour inflection only. No level or absolute pitch in geometry.
            hz = self.timeline["channels"]["f0"]
            previous = hz[max(0, i - 5)]
            delta = max(-0.05, min(0.05, (hz[i] - previous) / 4000)) if previous else 0.0
            return Mouth(0.78, 0.48, 0.29 + delta)
        return Mouth(0.77, 0.21, 0.3)

    def _prepare_groove(self, s):
        from bisect import bisect_left

        grid = s["grid"]
        beats = [e["time"] for e in s["events"] if e["kind"] == "beat"]
        if len(beats) < 2:
            return
        local = s["tempo"]["local"]
        confidence = [r["time"] for r in local]
        starts = [r["start"] for r in s["sections"]]
        ch = s["channels"]
        controls = []
        gain = 0.0
        for i, e in enumerate(ch["energy"]):
            t = i * grid
            j = max(0, min(len(beats) - 2, bisect_right(beats, t) - 1))
            phase = j + (t - beats[j]) / max(0.1, beats[j + 1] - beats[j])
            q = (
                local[min(len(local) - 1, bisect_left(confidence, t))]["confidence"]
                if local
                else 0.25
            )
            tags = s["sections"][max(0, bisect_right(starts, t) - 1)]["tags"] if starts else {}
            power = 0.65 * e + 0.18 * ch["bass"][i] + 0.17 * ch["drums"][i]
            target = _clip(
                power
                * (0.55 + q)
                * (1 - 0.55 * max(tags.get("breakdown", 0), tags.get("quiet", 0)))
            )
            gain += (target - gain) * (1 - math.exp(-grid / 0.55))
            controls.append((phase, gain))
        self._groove = (grid, controls)

    def motion(self, time, tempo, phase, manual):
        if not self._groove:
            return time, 1.0
        grid, values = self._groove
        pos = max(0.0, min(len(values) - 1, time / grid))
        j = int(pos)
        beat, amount = [
            a + (b - a) * (pos - j) for a, b in zip(values[j], values[min(j + 1, len(values) - 1)])
        ]
        return (time if manual else phase + beat * 60 / tempo), amount

    def document(self, words, authored, recognised, display):
        return dict(
            schema=SCHEMA,
            rate=self.rate,
            sources=self.sources,
            authored=authored,
            recognised=recognised,
            performed=[occurrence(w, self.rate, i) for i, w in enumerate(words)],
            display=display,
            observations=self.timeline,
            frames=dict(
                sample=self.times,
                activity=self.activity,
                attack=self.attack,
                release=self.release,
                continuity=self.continuity,
                articulation=self.classes,
                illumination=self.light,
            ),
            uncertainty="heuristic; event boundaryUncertainty in seconds",
        )


def project(timeline, stem, musical=None, structure=None, include_gaps=True):
    if not timeline or timeline.get("schema") != "protoke.acoustic-performance/2":
        return None
    ch = timeline.get("channels") or {}
    n = len(ch.get("level", []))
    if (
        not n
        or not timeline.get("sampleRate", 0) > 0
        or not ch.get("hop", 0) > 0
        or "origin" not in ch
        or not isinstance(timeline.get("events"), list)
        or any(
            len(ch.get(k, [])) != n
            for k in ("f0", "voicing", "high", "low", "flatness", "centroid")
        )
    ):
        return None
    sources = [
        {k: s[k] for k in ("id", "role", "sha256", "offsetUs") if k in s}
        for s in (musical or {}).get("sources", {}).values()
    ]
    if not sources:
        sources = [dict(id="master", role="master", offsetUs=0)]
    if stem and not any(s.get("role") == "vocals" for s in sources):
        sources.append(dict(id="lead", role="vocals", offsetUs=0))
    try:
        return Evidence(timeline, sources, structure, include_gaps)
    except (TypeError, KeyError, ValueError, IndexError, OverflowError):
        # A partial cache must not prevent the legacy visor from exporting.
        return None
