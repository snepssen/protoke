"""Reconstruct and persist a song's editable performance from local evidence."""
from bisect import bisect_left
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import ipa_model
import karaoke_timing
import lyric_sync
import lyrics_engine
import platform_support


ANALYSIS_VERSION = 1
PROJECT_VERSION = 2
MODES = ("adaptive", "phrase", "word", "syllable", "progressive")


def identity(path):
    p = Path(path).resolve()
    info = p.stat()
    return ipa_model.digest(p, info.st_mtime_ns, info.st_size)


def sidecar(audio, suffix):
    return Path(audio).with_suffix(suffix)


def read(path):
    try:
        value = json.loads(path.read_bytes())
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def preferences(audio):
    value = read(sidecar(audio, ".karaoke.json"))
    return value if value.get("audioSHA256") == identity(audio) else {}


def save_preferences(audio, **selected):
    lyric_sync.write_json(sidecar(audio, ".karaoke.json"),
                          {**preferences(audio), **selected, "audioSHA256": identity(audio)})


def written_pieces(text, syllables):
    # Automatic mapping is deliberately limited to words for which this
    # conservative English spelling heuristic accounts for every vowel group.
    if not re.fullmatch(r"[a-zA-Z]+", text) or len(syllables) < 2:
        return None
    vowels = list(re.finditer(r"[aeiouy]+", text, re.IGNORECASE))
    if len(vowels) != len(syllables) or text.lower().endswith("e"):
        return None
    ends = [0, *(max(left.end(), right.start() - 1) for left, right in zip(vowels, vowels[1:])), len(text)]
    return [text[start:end] for start, end in zip(ends, ends[1:])]


def project(report, raw, baseline, duration):
    """Keep distinct audio occurrences and leave unsupported sounds unlabelled."""
    acoustic = report.get("enhancement", {}).get("words", [])
    performance = report.get("performance", {})
    events = performance.get("events", [])
    source = [w for line in report.get("lyrics", {}).get("lines", []) for w in line["words"]]
    rate = report.get("sampleRate", 16000)
    if rate <= 0:
        raise ValueError("Invalid performance audio clock.")
    placed = []
    primary = {event["sourceWordIDs"][0]: event["id"] for event in events
               if event["kind"] in ("matched", "partial") and len(event["sourceWordIDs"]) == 1}
    for word, timing in zip(source, acoustic):
        if "onset" not in timing or "offset" not in timing:
            continue
        identifier = timing["id"]
        start, end = (timing[edge]["sample"] / rate for edge in ("onset", "offset"))
        start_source, end_source = (timing[edge]["provenance"] for edge in ("onset", "offset"))
        record = {"text": word["text"], "start": start, "end": end, "sourceWordIDs": [identifier],
                  "occurrenceID": "written:" + identifier, "reportEventID": primary.get(identifier), "kind": "matched",
                  "timingStatus": "provisional" if timing.get("review") in ("conflictingEvidence", "relocation", "suspectedTruncation")
                  else "acoustic" if (start_source, end_source) != ("preservedASR", "preservedASR") else "recognised",
                  "onsetSource": start_source, "offsetSource": end_source}
        syllables = timing.get("syllables", [])
        pieces = written_pieces(word["text"], syllables)
        if pieces:
            record["supportedSyllables"] = [
                {"text": piece, "start": syllable["span"]["start"] / rate,
                 "end": syllable["span"]["end"] / rate, "graphemes": list(piece)}
                for piece, syllable in zip(pieces, syllables)]
        elif len(syllables) == 1 and re.fullmatch(r"[a-zA-Z]+", word["text"]):
            span = syllables[0]["span"]
            record["supportedSyllables"] = [{"text": word["text"], "start": span["start"] / rate,
                                             "end": span["end"] / rate, "graphemes": list(word["text"])}]
        phones = [{"symbol": phone["expected"]["symbol"], "start": phone["span"]["start"] / rate,
                   "end": phone["span"]["end"] / rate} for syllable in syllables for phone in syllable.get("phones", [])
                  if "span" in phone and start <= phone["span"]["start"] / rate < phone["span"]["end"] / rate <= end]
        if phones:
            record["acousticPhones"] = phones
        placed.append(record)

    def insert(word):
        start, end = word["start"], min(word["end"], duration)
        if not 0 <= start < end:
            return
        index = bisect_left(timeline, start, key=lambda value: value["start"])
        if index > 0 and timeline[index - 1]["end"] > start + 1e-8:
            return
        if index < len(timeline) and timeline[index]["start"] < end - 1e-8:
            return
        timeline.insert(index, dict(word, end=end))

    timeline = []
    for word in sorted(placed or baseline, key=lambda item: item["start"]):
        if word.get("timing_reliable", True):
            insert(word)
    for event in events:
        if event["kind"] not in ("added", "repeated") or not event.get("text"):
            continue
        span = event["span"]
        start, end = span["start"] / rate, span["end"] / rate
        # A corroborated repeated phrase can cover written anchors already
        # assigned to that performance. Use its group timing instead of
        # dropping the repeat or displaying those same words twice.
        if (event["kind"] == "repeated" and event.get("unit") == "phrase"
                and event.get("acousticSimilarity", 0) >= 0.85 and event.get("repeatOf")):
            ids = set(event["sourceWordIDs"])
            overlaps = [w for w in timeline if w["start"] < end and w["end"] > start]
            if overlaps and all(w.get("sourceWordIDs") and set(w["sourceWordIDs"]) <= ids and
                                w["kind"] == "matched" and not w.get("manual") and
                                start <= w["start"] and w["end"] <= end + 0.025 for w in overlaps):
                timeline = [w for w in timeline if w not in overlaps]
        insert({"text": event["text"], "start": start, "end": end,
                "sourceWordIDs": event["sourceWordIDs"], "occurrenceID": event["id"],
                "kind": event["kind"], "timingStatus": "acoustic"})
    # When phone evidence is unavailable, ASR carries the lyrics and any
    # uncovered observations. With phone evidence, the remaining observations
    # stay accessible in the raw transcript and diagnostics for audition.
    if not report:
        for i, word in enumerate(raw):
            insert(dict(word, occurrenceID=f"asr:{i}", kind="observation", timingStatus="provisional"))
    if not timeline:
        return [], {"unresolved": len(source or baseline), "provisional": 0}
    for i, word in enumerate(timeline):
        word.setdefault("occurrenceID", f"baseline:{i}")
        word.setdefault("kind", "matched")
        word.setdefault("timingStatus", "recognised")
    summary = {"unresolved": len([w for w in acoustic if not w.get("onset")]) if acoustic else
               sum(w.get("timing_reliable") is False for w in baseline),
               "provisional": sum(w["timingStatus"] == "provisional" for w in timeline),
               "added": sum(w["kind"] == "added" for w in timeline),
               "repeated": sum(w["kind"] == "repeated" for w in timeline),
               "fragments": sum(w["kind"] in ("unidentified", "possibleEcho") or not w.get("text") for w in events),
               "syllables": sum(len(w.get("supportedSyllables", [])) for w in timeline)}
    return [line["words"] for line in lyrics_engine.group_lines(timeline, max_chars=56, max_words=8)], summary


def recognise(audio, stem, raw, lyrics, baseline, duration, stage, diagnostic, progress=lambda value: None, *, portable=False):
    """Use a project snapshot plus a shared waveform posterior cache."""
    audio_sha = identity(audio)
    path = sidecar(audio, ".performance.json")
    correction = sidecar(audio, ".performance.sync.json")
    saved = read(path)
    command = os.environ.get("PROTOKE_PHONETIC_CLI")
    espeak = shutil.which("espeak-ng")
    model = ipa_model.discover() if command and espeak else None
    content = {"lyrics": lyrics, "transcript": raw, "baseline": baseline}
    inputs = [ANALYSIS_VERSION, audio_sha, identity(stem) if stem else None, content]
    signature = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
    key = hashlib.sha256(json.dumps([*inputs, ipa_model.REVISION if model else None],
                                    sort_keys=True).encode()).hexdigest()
    if saved.get("version") in (1, PROJECT_VERSION) and saved.get("audioSHA256") == audio_sha and saved.get("lines"):
        deferred = model and lyrics.strip() and not saved.get("report")
        matching = saved.get("version") == PROJECT_VERSION and saved.get("key") == key and not deferred
        edited = correction.is_file() and lyric_sync.Draft(correction, saved["lines"], duration).edits
        portable_match = (portable and saved.get("version") == PROJECT_VERSION
                          and saved.get("inputSignature") == signature)
        if matching or edited or portable_match:
            diagnostic("Reusing the saved performance.")
            return saved, correction
    report = {}
    state = "ASR timing · acoustic model unavailable in Settings" if lyrics.strip() else "No timed lyrics found"
    report_path = None
    if model and lyrics.strip():
        root = Path(platform_support.cache_dir()) / "recognition"
        root.mkdir(parents=True, exist_ok=True)
        cached = root / (key + ".phonetics.json")
        report = read(cached)
        if not report:
            with tempfile.TemporaryDirectory(prefix="analysis-", dir=root) as temporary:
                request = Path(temporary) / "request.json"
                output = Path(temporary) / "result.json"
                lyric_sync.write_json(request, content)
                argv = [command, "recognise", "--project", request, "--audio", audio, "--model", model[0],
                        "--onnx-vocab", model[1], "--espeak", espeak, "--cache", root / "posteriors", "--output", output]
                if stem:
                    argv.extend(["--stem", stem])
                with subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True) as worker:
                    for line in worker.stderr:
                        if line.startswith("stage:"):
                            stage(line.strip().partition(":")[2])
                        elif line.startswith("progress:"):
                            progress(float(line.strip().partition(":")[2]))
                        else:
                            diagnostic(line.strip())
                    code = worker.wait()
                if code == 0:
                    os.replace(output, cached)
                    report = read(cached)
                else:
                    state = "ASR timing · acoustic analysis could not finish"
        if report:
            report_path = str(cached)
            state = "Acoustic timing ready"
    stage("karaoke")
    lines, summary = project(report, raw, baseline, duration)
    summary["analysis"] = state
    if not lines:
        return dict(summary=summary), correction
    value = {"version": PROJECT_VERSION, "audioSHA256": audio_sha, "key": key, "lines": lines,
             "summary": summary, "report": report_path, "inputSignature": signature}
    lyric_sync.write_json(path, value)
    return value, correction


def presentation(words, lines, mode, fps=60):
    """Choose one stable visual policy per phrase, using the same cues as ASS."""
    source_lines = lines if lines is not None else [line["words"] for line in lyrics_engine.group_lines(words)]
    changes = {}
    for line in source_lines:
        timed = [w for w in line if w.get("timing_reliable", True)]
        if not timed:
            continue
        span = timed[-1]["end"] - timed[0]["start"]
        dense = len(timed) >= 3 and span > 0 and (
            len(timed) / span >= 7 or sum((w["end"] - w["start"]) * fps < 4 for w in timed) * 2 >= len(timed))
        for word in timed:
            choice = mode
            items = word.get("supportedSyllables", [])
            seconds = word["end"] - word["start"]
            workable = items and all((s["end"] - s["start"]) * fps >= 4 for s in items)
            if mode == "adaptive":
                choice = "phrase" if dense else "progressive" if workable and seconds >= 0.65 else (
                    "syllable" if workable and len(items) > 1 else "word")
            value = dict(word, presentation=choice)
            if choice in ("syllable", "progressive") and not word.get("manual") and workable:
                units = karaoke_timing._units(items, word, choice)
                if units:
                    value["karaokeUnits"] = units
                else:
                    value["presentation"] = "word"
            changes[id(word)] = value
    return ([changes.get(id(word), word) for word in words],
            [[changes.get(id(word), word) for word in line] for line in source_lines])
