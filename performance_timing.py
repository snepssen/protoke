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
import stage_health
from performance_evidence import presentation_units


ANALYSIS_VERSION = 1
PROJECT_VERSION = 2
#: How words become the published timeline. 2 kept words that slightly overlap
#: by cutting them; 3 keeps their measured ends too and cuts only for display.
TIMELINE = 3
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


#: Words closer together than this start as one, so only the first is shown.
SAME_START = 0.02
#: An unlisted sung word may shorten the lyric before it by up to this much.
SMALL_OVERLAP = 0.08


def display(words, lines=None):
    """Words as they can be shown: one highlight at a time, in singing order.

    The published words keep their measured ends, which may reach into the
    next word or run under a second voice. A shown word ends where the next
    one starts. Hand timing stays exact. The input is not changed.
    """
    changes = {}
    order = sorted((w for w in words if w.get("timing_reliable", True)), key=lambda w: w["start"])
    last = None
    for source in order:
        word = source
        if last is not None and changes.get(id(last), last)["end"] > word["start"] + 1e-8:
            shown = changes.get(id(last), last)
            fixed = bool(last.get("manual"))
            if not fixed and word["start"] - shown["start"] >= SAME_START:
                changes[id(last)] = _cut(shown, shown["start"], word["start"])
            elif fixed and word.get("manual"):
                pass                    # two hand-set words: the renderer takes them in turn
            elif fixed and word["end"] - shown["end"] >= SAME_START:
                changes[id(source)] = _cut(word, shown["end"], word["end"])
            elif word.get("manual"):    # hand timing wins the shared moment
                changes[id(last)] = dict(shown, end=shown["start"], timing_reliable=False)
            else:                       # sung at the same moment: readable, not highlighted
                changes[id(source)] = dict(word, end=word["start"], timing_reliable=False)
                continue
        last = source
    if not changes:
        return words, lines
    return ([changes.get(id(word), word) for word in words],
            None if lines is None else [[changes.get(id(word), word) for word in line] for line in lines])


def _cut(word, start, end):
    result = dict(word, start=start, end=end)
    for key in ("supportedSyllables", "acousticPhones", "supportedGroups"):
        if key in result:
            result[key] = inside(result[key], start, end)
            if not result[key]:
                del result[key]
    return result


def without_overlaps(words, others=()):
    """Every word, each ending where the next begins. Hand timing stays exact."""
    result = [dict(word) for word in sorted(words, key=lambda item: item["start"])]
    for word, after in zip(result, result[1:]):
        if word["end"] <= after["start"] or after["start"] - word["start"] < SAME_START:
            continue
        if not word.get("manual"):
            word["end"] = after["start"]
        elif not after.get("manual") and after["end"] - word["end"] >= SAME_START:
            after["start"] = word["end"]
    starts = sorted(word["start"] for word in others)
    for word in result:
        index = bisect_left(starts, word["start"] + SAME_START)
        if (index < len(starts) and not word.get("manual")
                and 0 < word["end"] - starts[index] <= SMALL_OVERLAP):
            word["end"] = starts[index]
    return result


def inside(items, start, end):
    """Supported sounds cut to the word that holds them."""
    return [dict(item, start=max(item["start"], start), end=min(item["end"], end)) for item in items
            if min(item["end"], end) - max(item["start"], start) > 1e-4]


def project(report, raw, baseline, duration, version=TIMELINE):
    """Keep distinct audio occurrences and leave unsupported sounds unlabelled.

    The words and their edges come from recognition. On the hand-timed
    excerpts the phoneme pass moved edges for the worse, so its report adds
    sounds inside words, and words only where nothing else is sung.

    Each word keeps the edges it was recognised with, even where two overlap;
    `display` makes the copy that can be highlighted. `version` 2 cuts the
    words here instead, as projects saved by it did.
    """
    acoustic = report.get("enhancement", {}).get("words", [])
    performance = report.get("performance", {})
    events = performance.get("events", [])
    source = [w for line in report.get("lyrics", {}).get("lines", []) for w in line["words"]]
    rate = report.get("sampleRate", 16000)
    details = {}

    def normalised(text):
        return "".join(letter for letter in text.casefold() if letter.isalnum())

    def detailed(word):
        record = next((found for shift in (0, -.001, .001) if (found := details.get(
            (normalised(word["text"]), round(word["start"] + shift, 3))))), None)
        if record is None:
            return word
        return {**word, **{key: record[key] for key in
                ("sourceWordIDs", "reportEventID", "supportedSyllables", "acousticPhones") if key in record}}

    if rate <= 0:
        raise ValueError("Invalid performance audio clock.")
    placed, recovered = [], []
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
        original = timing.get("baseline", {}).get("span")
        if original:
            details[normalised(word["text"]), round(original["start"] / rate, 3)] = record
        else:
            recovered.append(record)

    def insert(word):
        """Add a word where nothing else is sung. False when something is."""
        start, end = word["start"], min(word["end"], duration)
        if not 0 <= start < end:
            return None
        index = bisect_left(timeline, start, key=lambda value: value["start"])
        if index > 0 and timeline[index - 1]["end"] > start + 1e-8:
            return False
        if index < len(timeline) and timeline[index]["start"] < end - 1e-8:
            return False
        timeline.insert(index, dict(word, end=end))
        return True

    def edges(word):
        return word.get("_edges") or (word["start"], word["end"])

    def simultaneous(word):
        """Add a second voice: a word recognised beside another, not another spelling of it."""
        if version < 3 or not 0 <= word["start"] < min(edges(word)[1], duration):
            return
        others = [w for w in timeline if edges(w)[0] < edges(word)[1] and edges(w)[1] > edges(word)[0]]
        heard = {round(w["start"], 3) for w in raw}
        if all(round(edges(w)[0], 3) in heard for w in others):
            index = bisect_left(timeline, word["start"], key=lambda value: value["start"])
            timeline.insert(index, dict(word))

    def measured(words):
        return [dict(word, _edges=(word["start"], word["end"])) for word in words]

    timeline = []
    reliable = [word for word in baseline if word.get("timing_reliable", True)]
    for word in without_overlaps(measured([detailed(word) for word in reliable] or placed), raw):
        if insert(word) is False and not any(
                abs(edges(w)[0] - edges(word)[0]) < SAME_START and normalised(w["text"]) == normalised(word["text"])
                for w in timeline):
            simultaneous(word)
    for word in recovered if reliable else []:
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
                                w.get("kind") == "matched" and not w.get("manual") and
                                start <= w["start"] and w["end"] <= end + 0.025 for w in overlaps):
                timeline = [w for w in timeline if w not in overlaps]
        insert({"text": event["text"], "start": start, "end": end,
                "sourceWordIDs": event["sourceWordIDs"], "occurrenceID": event["id"],
                "kind": event["kind"], "timingStatus": "acoustic"})
    # Recognition also carries what was sung but not written.
    if reliable or not report:
        for i, word in enumerate(without_overlaps(measured(raw))):
            word.update(occurrenceID=f"asr:{i}", kind="observation", timingStatus="provisional")
            if insert(word) is False and not any(
                    abs(edges(w)[0] - edges(word)[0]) < SAME_START for w in timeline):
                simultaneous(word)
    if not timeline:
        return [], {"unresolved": len(source or baseline), "provisional": 0}
    for i, word in enumerate(timeline):
        start, end = word.pop("_edges", (word["start"], word["end"]))
        if version >= 3:
            word.update(start=start, end=min(end, duration))
        for key in ("supportedSyllables", "acousticPhones"):
            if key in word:
                word[key] = inside(word[key], word["start"], word["end"])
                if not word[key]:
                    del word[key]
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


def observed(path, raw, duration):
    """An editable timeline of the recogniser's own words, keeping corrections made to an earlier one."""
    drafts = []
    for version in (TIMELINE, 2):
        lines, _ = project({}, raw, raw, duration, version)
        if lines:
            drafts.append(lyric_sync.Draft(path, lines, duration))
    return next((draft for draft in drafts if draft.edits), drafts[0] if drafts else None)


def input_signature(audio, stem, raw, lyrics, baseline):
    """What a saved performance was made from, wherever its project now lives."""
    inputs = [ANALYSIS_VERSION, identity(audio), identity(stem) if stem else None,
              {"lyrics": lyrics, "transcript": raw, "baseline": baseline}]
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def made_from(audio, stem, raw, lyrics, baseline):
    """True when the saved performance beside this song came from exactly these words."""
    saved = read(sidecar(audio, ".performance.json"))
    return bool(saved.get("version") == PROJECT_VERSION and saved.get("lines") and saved.get("inputSignature")
                and saved.get("audioSHA256") == identity(audio)
                and saved["inputSignature"] == input_signature(audio, stem, raw, lyrics, baseline))


def has_evidence(audio):
    """Whether this song was last prepared with the acoustic pass's vocal events."""
    return read(sidecar(audio, ".performance.json")).get("evidence") is True


def mark(audio, value, **facts):
    """Add facts to the saved performance, writing it only when something changes."""
    if value.get("lines") and any(value.get(name) != fact for name, fact in facts.items()):
        value.update(facts)
        lyric_sync.write_json(sidecar(audio, ".performance.json"), value)


def refinement(audio, raw, lyrics, words):
    """Music-aware words with what they were made from, to keep in the song's own file. The
    analysis cache knows files by path and program, so it does not survive a move or an update."""
    made = [identity(audio), [[w["text"], w["start"], w["end"]] for w in raw], lyrics]
    return {"from": hashlib.sha256(json.dumps(made).encode()).hexdigest(), "words": words}


def refined(audio, raw, lyrics):
    """The refinement saved with this song, if it was made from these recognised words."""
    kept = read(sidecar(audio, ".performance.json")).get("refined")
    same = isinstance(kept, dict) and kept.get("words") and kept.get("from") == refinement(audio, raw, lyrics, [])["from"]
    return kept if same else None


def as_saved(audio, project, transcript, lyrics, pasted):
    """Whether an opened project still has the recognised words and lyrics it was saved with, so
    that its saved performance stands. `project` maps the manifest's assets to their checksums."""
    saved = read(sidecar(audio, ".performance.json"))
    if (saved.get("version") != PROJECT_VERSION or not saved.get("lines") or saved.get("refined")
            or saved.get("audioSHA256") != identity(audio)):
        return False
    paste = sidecar(audio, ".written-lyrics.json")
    written = project.get("timing.written-lyrics.json")
    if written != (identity(paste) if paste.is_file() else None) and (written or read(paste).get("text")):
        return False
    return (bool(transcript) and project.get("timing.words.json") == identity(transcript)
            and (pasted or project.get("lyrics") == (identity(lyrics) if lyrics else None)))


def recognise(audio, stem, raw, lyrics, baseline, duration, stage, diagnostic, progress=lambda value: None, *,
              portable=False, keep=False, health=lambda status, detail="", **facts: None):
    """Use a project snapshot plus a shared waveform posterior cache.

    `keep` holds on to a saved performance whatever it was made from.
    `health` is told what the phoneme pass did for this song (stage_health).
    """
    audio_sha = identity(audio)
    path = sidecar(audio, ".performance.json")
    correction = sidecar(audio, ".performance.sync.json")
    saved = read(path)
    command = os.environ.get("PROTOKE_PHONETIC_CLI")
    espeak = shutil.which("espeak-ng")
    available, runtime = ipa_model.capability()
    model = ipa_model.discover() if available == stage_health.READY else None
    content = {"lyrics": lyrics, "transcript": raw, "baseline": baseline}
    inputs = [ANALYSIS_VERSION, audio_sha, identity(stem) if stem else None, content]
    signature = input_signature(audio, stem, raw, lyrics, baseline)
    root = Path(platform_support.cache_dir()) / "recognition"

    def key_for(analysed):
        return hashlib.sha256(json.dumps([*inputs, [ipa_model.REVISION, runtime] if analysed else None, TIMELINE],
                                         sort_keys=True).encode()).hexdigest()

    # Sounds found before the model was removed stay.
    kept = (available in (stage_health.MODEL_ABSENT, stage_health.MODEL_INCOMPATIBLE)
            and bool(read(root / (key_for(True) + ".phonetics.json"))))
    key = key_for(bool(model) or kept)
    if saved.get("version") in (1, PROJECT_VERSION) and saved.get("audioSHA256") == audio_sha and saved.get("lines"):
        deferred = model and lyrics.strip() and not saved.get("report")
        matching = saved.get("version") == PROJECT_VERSION and saved.get("key") == key and not deferred
        edited = correction.is_file() and lyric_sync.Draft(correction, saved["lines"], duration).edits
        portable_match = (portable and saved.get("version") == PROJECT_VERSION
                          and saved.get("inputSignature") == signature)
        # Its sounds cannot be found again without the model.
        sounding = (not model and saved.get("version") == PROJECT_VERSION and saved.get("inputSignature") == signature
                    and (saved.get("report") or saved.get("phonemes") in stage_health.RAN))
        if matching or edited or portable_match or sounding or keep:
            diagnostic("Reusing the saved performance.")
            if saved.get("report") or saved.get("phonemes") in stage_health.RAN:
                health(stage_health.REUSED, "From this song's saved timing.", **sounds(saved))
            elif not lyrics.strip():
                health(stage_health.NOT_NEEDED, "There are no words to look inside.")
            else:
                health(stage_health.KEPT, "The saved timing was made without this stage and stays as it was.")
            return saved, correction
    report = {}
    state = "ASR timing · acoustic model unavailable in Settings" if lyrics.strip() else "No timed lyrics found"
    report_path = None
    outcome, explanation = available, ipa_model.EXPLANATIONS.get(available, "")
    if not lyrics.strip():
        outcome, explanation = stage_health.NOT_NEEDED, "There are no words to look inside."
    if (model or kept) and lyrics.strip():
        root.mkdir(parents=True, exist_ok=True)
        cached = root / (key + ".phonetics.json")
        report = read(cached)
        outcome, explanation = stage_health.REUSED, "From an earlier analysis of the same recording and words."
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
                    outcome, explanation = stage_health.SUCCEEDED, ""
                else:
                    state = "ASR timing · acoustic analysis could not finish"
                    outcome = stage_health.FAILED
                    explanation = "The analysis stopped before it finished. Word timing is not affected."
        if report:
            report_path = str(cached)
            state = "Acoustic timing ready"
    stage("karaoke")
    lines, summary = project(report, raw, baseline, duration)
    summary["analysis"] = state
    facts = sounds({"lines": lines}) if outcome in stage_health.RAN else {}
    health(outcome, explanation, runtime=runtime if model or kept else None,
           model=ipa_model.REVISION if model or kept else None, **facts)
    if not lines:
        return dict(summary=summary), correction
    value = {"version": PROJECT_VERSION, "audioSHA256": audio_sha, "key": key, "lines": lines,
             "summary": summary, "report": report_path, "inputSignature": signature, "phonemes": outcome}
    lyric_sync.write_json(path, value)
    return value, correction


def sounds(value):
    """How many words carry measured sounds, for the stage record."""
    words = [word for line in value["lines"] for word in line]
    return {"words": len(words), "wordsWithSounds": sum(bool(word.get("acousticPhones")) for word in words)}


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
            items, unit_kind = presentation_units(word)
            seconds = word["end"] - word["start"]
            workable = items and all((s["end"] - s["start"]) * fps >= 4 for s in items)
            if mode == "adaptive":
                choice = "phrase" if dense else "progressive" if workable and seconds >= 0.65 else (
                    "syllable" if workable and len(items) > 1 else "word")
            value = dict(word, presentation=choice)
            if choice in ("syllable", "progressive") and not word.get("manual") and workable:
                units = karaoke_timing._units(items, word, "syllable" if unit_kind == "group" else choice)
                if units:
                    value["karaokeUnits"] = units
                else:
                    value["presentation"] = "word"
            changes[id(word)] = value
    return ([changes.get(id(word), word) for word in words],
            [[changes.get(id(word), word) for word in line] for line in source_lines])
