"""Apply an explicitly published phonetic display overlay to a current Sync draft."""
from functools import lru_cache
import hashlib
import json
import math
from pathlib import Path


MODES = {"syllable", "progressive"}


@lru_cache(maxsize=32)
def _audio_digest(path, modification, size):
    with path.open("rb") as handle:
        digest = hashlib.sha256()  # hashlib.file_digest needs Python 3.11.
        while block := handle.read(1 << 20):
            digest.update(block)
        return digest.hexdigest()


def read_overlay(audio):
    audio = Path(audio).resolve()
    sidecar = audio.with_suffix(".phonetics.json")
    try:
        if sidecar.stat().st_size > 32 * 1024 * 1024:
            return None
        overlay = json.loads(sidecar.read_bytes()).get("karaoke")
        if not isinstance(overlay, dict) or overlay.get("version") != 1 or overlay.get("mode") not in MODES | {"word"}:
            return None
        info = audio.stat()
        if overlay.get("audioSHA256") != _audio_digest(audio, info.st_mtime_ns, info.st_size):
            return None
        if not isinstance(overlay.get("words"), list):
            return None
        return overlay
    except (OSError, ValueError, AttributeError, UnicodeError):
        return None


def _seconds(value):
    return type(value) in (float, int) and math.isfinite(value) and value >= 0


def _units(items, word, mode):
    if not isinstance(items, list) or not items or len(items) > min(32, len(word["text"])):
        return []
    combined = ""
    previous = word["start"]
    for item in items:
        if not isinstance(item, dict):
            return []
        text, start, end = (item.get(key) for key in ("text", "start", "end"))
        if (not isinstance(text, str) or not text or not _seconds(start) or not _seconds(end)
                or not previous - 1e-8 <= start < end <= word["end"] + 1e-8):
            return []
        combined += text
        previous = end
    if combined != word["text"]:
        return []
    cues = []
    offset = 0
    for item in items:
        text, start, end = item["text"], round(item["start"] * 100), round(item["end"] * 100)
        if start >= end:
            return []
        clusters = item.get("graphemes", [])
        if (mode != "progressive" or not isinstance(clusters, list) or not clusters
                or not all(isinstance(s, str) and s for s in clusters) or "".join(clusters) != text):
            clusters = [text]
        # Progress through whole, user-written graphemes. Only this display
        # interpolation uses uniform subdivisions.
        prefix = combined[:offset]
        for i in range(len(clusters)):
            lo = start + (end - start) * i // len(clusters)
            hi = start + (end - start) * (i + 1) // len(clusters)
            if lo < hi:
                active = "".join(clusters[:i + 1])
                cues.append(dict(start=lo / 100, end=hi / 100, prefix=prefix, active=active,
                                 suffix=combined[offset + len(active):]))
        offset += len(text)
    return cues


def project_timeline(words, lines, overlay, duration):
    if not overlay or not _seconds(duration):
        return words, lines
    result = list(words)
    used = set()
    for saved in overlay["words"]:
        if not isinstance(saved, dict):
            continue
        i = saved.get("index")
        if type(i) is not int or not 0 <= i < len(words) or i in used:
            continue
        source = words[i]
        reliable = source.get("timing_reliable", True)
        if (source["text"] != saved.get("text") or reliable is not saved.get("baselineReliable")
                or source.get("manualUntimed") or bool(source.get("manual")) is not saved.get("baselineManual")):
            continue
        if [round(source[s] * 1_000_000) for s in ("start", "end")] != saved.get("baselineMicroseconds"):
            continue
        word = dict(source)
        if (not source.get("manual") and ("approvedStart" in saved or "approvedEnd" in saved)
                and (reliable or ("approvedStart" in saved and "approvedEnd" in saved))):
            start = saved.get("approvedStart", word["start"])
            end = saved.get("approvedEnd", word["end"])
            previous = next((w["end"] for w in reversed(result[:i]) if w.get("timing_reliable", True)), 0)
            following = next((w["start"] for w in result[i + 1:] if w.get("timing_reliable", True)), duration)
            lower = min(previous, word["start"]) if reliable else previous
            upper = max(following, word["end"]) if reliable else following
            if (_seconds(start) and _seconds(end) and lower - 1e-8 <= start
                    and end <= min(upper, duration) + 1e-8 and end - start >= 0.06 - 1e-8):
                word.update(start=start, end=end, timing_reliable=True)
        if overlay["mode"] in MODES and word.get("timing_reliable", True):
            units = _units(saved.get("syllables"), word, overlay["mode"])
            if units:
                word["karaokeUnits"] = units
        if word != source:
            result[i] = word
            used.add(i)
    if not used:
        return words, lines
    converted = None
    if lines is not None:
        # Draft.resolved and load_transcript share each word object with its line.
        projected = {id(words[i]): result[i] for i in used}
        converted = [[projected.get(id(word), word) for word in line] for line in lines]
    return result, converted
