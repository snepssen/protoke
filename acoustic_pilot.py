"""Orchestration and read-only presentation for the explicitly enabled Mac pilot."""
from collections import Counter
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys

import karaoke_timing
import performance_timing
import platform_support
import stage_health

MODES = ("word", "syllable", "sound", "adaptive")
SNAPSHOT = "protoke.e23.protected-projection/1"
POLICY = "E22-strict-additive"


def executable():
    helper = os.environ.get("PROTOKE_E23_CLI")
    return helper if sys.platform == "darwin" and helper and os.access(helper, os.X_OK) else None


def directory():
    return Path(os.environ.get("PROTOKE_E23_CACHE") or platform_support.cache_dir()) / "acoustic-pilot-v1"


def prepare(audio, voice, folder):
    """Call the standalone native analyzer. All inference is in the executable."""
    try:
        helper = executable()
        if not helper:
            return dict(status="unavailable", detail="The native pilot executable is unavailable."), None
        result_path = Path(folder) / "native-evidence.json"
        identity = performance_timing.identity(audio)
        native = [helper, os.fspath(audio), os.fspath(result_path), "--cache", os.fspath(directory() / "native")]
        if voice and Path(audio).resolve() != Path(voice).resolve():
            native += ["--voice", os.fspath(voice)]
        weights = os.environ.get("PROTOKE_E23_WEIGHTS")
        installed_weights = directory() / "models" / "e9-e10.json"
        if weights or installed_weights.is_file():
            native += ["--weights", weights or os.fspath(installed_weights)]
        subprocess.run(native, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=180, check=True)
        data = performance_timing.read(result_path)
        evidence = data.get("analysis") or {}
        if evidence.get("audioIdentity") != identity or evidence.get("schema") != "protoke.e23.native-spectral/1":
            raise ValueError("The native evidence clock does not match the track.")
        snapshot = read_projection(directory() / "projection" / (identity + ".json"), identity,
                                   evidence.get("rate"), evidence.get("sampleCount"))
        return dict(status="ready", mode="adaptive", source=evidence["lane"], cached=bool(data.get("cacheHit")),
                    observations=len(evidence.get("events", [])), researchModel=bool(evidence.get("modelIdentity")),
                    protectedProjection=bool(snapshot)), snapshot
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
        return dict(status="fallback", detail="Native analysis was unavailable. Existing lyric timing remains active.",
                    reason=type(error).__name__), None


FRESH = "protoke.e24.native-projection/1"
QUALIFICATION = "protoke.e24.qualification/1"


def _asset_state(helper):
    """(assets or None, stage_health status, explanation). Nothing here is run."""
    models = Path(os.environ.get("PROTOKE_E24_MODELS") or platform_support.cache_dir()) / "acoustic-pilot-e24"
    paths = {name: models / filename for name, filename in (
        ("spectral", "e9-e10.json"), ("ownership", "ownership.json"),
    )}
    espeak = shutil.which("espeak-ng")
    if not helper or not espeak:
        return None, stage_health.RUNTIME_ABSENT, "This build has no acoustic pilot, or eSpeak NG is missing."
    if not all(p.is_file() for p in paths.values()):
        return None, stage_health.MODEL_ABSENT, "The acoustic pilot's models are not installed."
    seal = performance_timing.read(models / "qualification.json")
    paths.update(helper=Path(helper), espeak=Path(espeak))
    identities = {name: performance_timing.identity(path) for name, path in paths.items()}
    if (seal.get("schema") != QUALIFICATION or seal.get("projection") != FRESH or
        seal.get("policy") != POLICY or seal.get("identities") != identities or
        seal.get("archiveParity") is not True or seal.get("freshAudioParity") is not True):
        return None, stage_health.QUALIFICATION, "The acoustic pilot's program or models are not the qualified ones."
    return (paths, identities, seal.get("profiles") or []), stage_health.READY, ""


def _fresh_assets(helper):
    return _asset_state(helper)[0]


def capability():
    """stage_health status for the pilot, without running it."""
    return _asset_state(executable())[1]


def _word_priors(words, recognised=(), supplied=False):
    """Offer a raw word only when its temporal match is unique."""
    from bisect import bisect_left

    tokens = sorted((w for w in recognised if type(w.get("start")) in (float, int) and
                     type(w.get("end")) in (float, int)), key=lambda w: w["start"])
    starts = [w["start"] for w in tokens]
    for w in sorted(words, key=lambda w: w.get("start") or 0):
        a,b = w.get("start"),w.get("end")
        text = w.get("text")
        if (not isinstance(text,str) or not text.strip() or len(text) > 256 or
            not all(type(v) in (float,int) and math.isfinite(v) for v in (a,b)) or not 0 <= a <= b):
            continue
        i,j = bisect_left(starts,a-.12),bisect_left(starts,b)
        matching = [r for r in tokens[i:j] if r.get("text") and
                    max(0,min(r["end"],b)-max(r["start"],a)) >= .65*max(.01,b-a,r["end"]-r["start"])]
        raw = matching[0]["text"] if supplied and len(matching) == 1 else None
        yield dict(text=text,start=a,end=b,recognised=raw,supplied=text if raw else None,
                   language=w.get("language","en-US"),
                   locked=bool(w.get("manual") or w.get("manualUntimed") or w.get("timing_reliable",True) is not True))


def prepare_fresh(audio, voice, folder, words, recognised=(), supplied=False,
                  health=lambda status, detail="", **facts: None):
    """Run the qualified E24 binary with audio, priors and local model assets."""
    try:
        assets, state, explanation = _asset_state(executable())
        if not assets:
            health(state, explanation + " Existing highlighting is used.")
            return dict(status="fallback", detail="Qualified E24 models or eSpeak NG are unavailable."), None
        paths, identities, profiles = assets
        root = Path(folder)
        word_path, result_path = root / "native-word-priors.json", root / "native-ownership.json"
        payload = json.dumps(list(_word_priors(words,recognised,supplied)),ensure_ascii=False,
                             allow_nan=False, separators=(",",":")).encode()
        word_path.write_bytes(payload)
        command = [os.fspath(paths["helper"]),os.fspath(audio),os.fspath(result_path),
                   "--weights",os.fspath(paths["spectral"]),"--ownership",os.fspath(paths["ownership"]),
                   "--words",os.fspath(word_path),"--espeak",os.fspath(paths["espeak"])]
        if voice and Path(audio).resolve() != Path(voice).resolve():
            command += ["--voice",os.fspath(voice)]
        subprocess.run(command,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,timeout=180,check=True)
        result = performance_timing.read(result_path)
        evidence, projection = result.get("analysis") or {}, result.get("projection") or {}
        identity = performance_timing.identity(audio)
        if (evidence.get("audioIdentity") != identity or evidence.get("schema") != "protoke.e23.native-spectral/1" or
            projection.get("schema") != FRESH or projection.get("source") != "fresh-native" or result.get("cacheHit") is not False or
            projection.get("policy") != POLICY or projection.get("audioSHA256") != identity or
            projection.get("weightsSHA256") != identities["ownership"] or
            projection.get("spectralWeightsSHA256") != identities["spectral"] or
            evidence.get("laneIdentity") != performance_timing.identity(voice or audio) or
            projection.get("wordInputSHA256") != sha256(payload).hexdigest() or
            projection.get("masterRate") != evidence.get("rate") or projection.get("masterSamples") != evidence.get("sampleCount") or
            not isinstance(projection.get("words"),list)):
            raise ValueError("The native ownership projection does not match the track and prior.")
        profile = dict(rate=projection["masterRate"], inputRate=projection["inputRate"], lane=evidence["lane"])
        if profile not in profiles:
            health(stage_health.QUALIFICATION, "The pilot is not qualified for this kind of recording. Existing highlighting is used.",
                   profile=profile)
            return dict(status="fallback", detail="This audio profile has no E24 timing qualification."), None
        locks = {(w["text"],round(w["start"]*projection["masterRate"]),round(w["end"]*projection["masterRate"]))
                 for w in _word_priors(words) if w["locked"]}
        projection["words"] = [w for w in projection["words"]
            if (w["text"],w["startSample"],w["endSample"]) not in locks]
        health(stage_health.SUCCEEDED, "" if projection["words"] else "No word had enough evidence to divide.",
               model=identities["ownership"], runtime=identities["helper"], words=len(json.loads(payload)),
               wordsWithSounds=len(projection["words"]), events=projection["occurrenceCount"], profile=profile)
        return dict(status="ready", mode="adaptive", source=evidence["lane"], cached=False,
                    observations=projection["occurrenceCount"], researchModel=True,
                    protectedProjection=bool(projection["words"]), freshOwnership=True), projection
    except (OSError,ValueError,TypeError,KeyError,subprocess.SubprocessError) as error:
        health(stage_health.FAILED, "The pilot stopped before it finished. Existing highlighting is used.")
        return dict(status="fallback", detail="Native ownership was unavailable. Existing lyric timing remains active.",
                    reason=type(error).__name__), None


def read_projection(path, audio_identity, rate, source_samples):
    try:
        if path.stat().st_size > 16 * 1024 * 1024:
            return None
        data = performance_timing.read(path)
    except OSError:
        return None
    if (data.get("schema") != SNAPSHOT or data.get("policy") != POLICY or
        data.get("audioSHA256") != audio_identity or type(rate) is not int or rate < 16000 or
        data.get("masterRate") != rate or data.get("masterSamples") != source_samples or
        not isinstance(data.get("words"), list)):
        return None
    return data


SOUND_TIMING = "protoke.word-sounds.projection/2"


def kept(parts, end, rate, mode):
    """Sound timing's parts in a word that now ends sooner. A last part too short to see joins the one before it."""
    parts, least = list(parts), 4 / 60 if mode == "adaptive" else .034
    while len(parts) > 1 and (end - parts[-1]["startSample"]) / rate < least:
        last = parts.pop()
        parts[-1] = dict(parts[-1], text=parts[-1]["text"] + last["text"], endSample=last["endSample"])
    return parts if len(parts) > 1 else []


def shown(projection, words, display):
    """The projection for the words as displayed.

    Ownership was decided on the published words, whose ends may reach into
    the next word. A displayed word ends sooner, so its last unit does too. A
    word that loses a whole unit has no sub-word highlight.
    """
    if not projection or words is display:
        return projection
    rate, timed = projection["masterRate"], projection.get("schema") == SOUND_TIMING
    changed = {}
    for word, visible in zip(words, display):
        if visible is not word:
            a, b = round(word["start"] * rate), round(word["end"] * rate)
            changed[word.get("text"), a, b] = visible
    entries = []
    for entry in projection["words"]:
        visible = changed.get(tuple(entry.get(k) for k in ("text", "startSample", "endSample")) if isinstance(entry, dict) else None)
        if visible is None:
            entries.append(entry)
            continue
        start, end = (round(visible[k] * rate) for k in ("start", "end"))
        if start != entry["startSample"] or visible.get("timing_reliable", True) is not True:
            continue
        modes = {mode: [dict(part, endSample=min(part["endSample"], end)) for part in parts]
                 for mode, parts in ((mode, kept(parts, end, rate, mode) if timed else parts) for mode, parts in entry["presentation"].items())
                 if parts and all(part["startSample"] < end for part in parts)}
        entries.append(dict(entry, endSample=end, presentation=modes))
    return dict(projection, words=entries)


def word_only(words, lines):
    return _remap(words, lines, {i: {**w, "karaokeUnits": [], "presentation": "word"}
                                for i, w in enumerate(words) if "karaokeUnits" in w or w.get("presentation") == "phrase"})


def _remap(words, lines, updates):
    if not updates:
        return words, lines
    replacements = {id(words[i]): new for i, new in updates.items()}
    new_words = [updates.get(i, w) for i, w in enumerate(words)]
    new_lines = [[replacements.get(id(w), w) for w in line] for line in lines] if lines is not None else None
    return new_words, new_lines


def project(words, lines, snapshot, mode):
    if mode == "word":
        return word_only(words, lines)
    if not snapshot or mode not in MODES:
        return words, lines

    rate = snapshot["masterRate"]
    def key(word):
        a,b = word.get("start"),word.get("end")
        if not all(type(v) in (float,int) and math.isfinite(v) for v in (a,b)):
            return None
        return word.get("text"),round(a*rate),round(b*rate)

    signatures = Counter(key(w) for w in words)
    rows = {}
    duplicates = set()
    for entry in snapshot["words"]:
        if not isinstance(entry, dict):
            continue
        text, start, end = (entry.get(k) for k in ("text","startSample","endSample"))
        if not isinstance(text,str) or type(start) is not int or type(end) is not int:
            continue
        k = (text,start,end)
        if k in rows:
            duplicates.add(k)
        rows[k] = entry

    updates = {}
    for i, word in enumerate(words):
        k = key(word)
        entry = rows.get(k)
        if (not entry or k in duplicates or signatures[k] != 1 or word.get("manual") or
            word.get("manualUntimed") or word.get("timing_reliable", True) is not True):
            continue
        modes = entry.get("presentation")
        if not isinstance(modes,dict):
            continue
        # Resolve at the local word. A weak spelling mapping leaves the ordinary
        # word or an already approved syllable path in place for this word only.
        settled = snapshot.get("schema") == SOUND_TIMING  # its adaptive choice is final
        order = ("adaptive",) if mode == "adaptive" and settled else ("adaptive","sound","syllable") if mode == "adaptive" else (
                 ("sound","syllable") if mode == "sound" else ("syllable",))
        for candidate in order:
            spans = modes.get(candidate)
            if not isinstance(spans,list) or not 1 < len(spans) <= 32:
                continue
            units=[]
            prev=entry["startSample"]
            for index, part in enumerate(spans):
                if not isinstance(part,dict):
                    break
                a,b,text = (part.get(k) for k in ("startSample","endSample","text"))
                expected_kind = "published-word" if index == 0 else "observed-internal"
                if (part.get("startKind") != expected_kind or type(a) is not int or type(b) is not int or
                    not prev == a < b <= entry["endSample"] or not isinstance(text,str) or not text):
                    break
                # The outer edges are the word's own. Music-model starts fall between
                # samples, so their rounded copies can lie just outside the word.
                units.append(dict(text=text,start=word["start"] if index == 0 else a/rate,
                                  end=word["end"] if index == len(spans)-1 and b == entry["endSample"] else b/rate))
                prev=b
            if len(units)!=len(spans) or prev!=entry["endSample"]:
                continue
            # The existing subtitle renderer and Sync view share centisecond
            # display units. The acoustic snapshot retains original samples.
            cues=karaoke_timing._units(units,word,"syllable")
            if len(cues)>1:
                updates[i]=dict(word,karaokeUnits=cues,presentation=candidate)
                break
    return _remap(words, lines, updates)
