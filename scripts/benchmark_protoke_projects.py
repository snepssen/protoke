#!/usr/bin/env python3
"""Compare archived ASR and acoustic alignment against hand-timed Protoke words.

Runs locally. Reads existing project sidecars, uses Protoke's vocal-stem path,
and emits aggregate and per-song statistics without exporting lyrics or audio.
Run with the project's Python environment and local IPA model and vocabulary.
"""
from __future__ import annotations

import argparse
from bisect import bisect_right
from contextlib import redirect_stdout
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from time import perf_counter

import numpy as np

from benchmark_phonetics import RATE, dump, export_evidence, load_ipa_model, read_pcm

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app
import lyric_sync
import lyrics_align
import lyrics_engine
import track_assets
import transcribe


def words(data):
    return [word for line in data["lines"] for word in line["words"]]


def load_project(audio):
    archived = lyrics_engine.load_words(audio.with_suffix(".words.json"))
    lyrics = track_assets.parse_track_lyrics(audio.with_suffix(".md"))
    clean_lines = track_assets.clean_reference_lines(lyrics["lines"])
    baseline, _ = lyrics_align.corrected_json(archived, clean_lines)
    baseline_lines = [line["words"] for line in baseline["lines"]]
    # Validate that the edits still apply to this exact historical ASR draft.
    draft = lyric_sync.Draft(audio.with_suffix(".sync.json"), baseline_lines, app.audio_duration(audio))
    sidecar = json.loads(audio.with_suffix(".sync.json").read_text())
    if sidecar["source"] != draft.source or sidecar["edits"] != draft.edits:
        raise ValueError(f"{audio.name}: the stored edits do not resolve against the archived transcript.")
    reviewed = json.loads(audio.with_suffix(".corrected.json").read_text())
    manual = {int(i): tuple(span) for i, span in draft.edits.items() if span is not None}
    rendered = {i: (w["start"], w["end"]) for i, w in enumerate(words(reviewed)) if w.get("manual") is True}
    draft_text = [word["text"] for word in draft.words]
    if manual != rendered or [word["text"] for word in words(reviewed)] != draft_text:
        raise ValueError(f"{audio.name}: manual edits and corrected export disagree.")
    return clean_lines, draft.words, manual


def prepare_lyrics(binary, lines, legacy, scratch, espeak):
    lyric_file = scratch / "expected.txt"
    source = "\n".join(lines)
    lyric_file.write_text(source)
    offsets = []
    position = 0
    tokens = []
    for line in lines:
        for token in re.finditer(r"\S+", line):
            offsets.append(position + len(line[:token.start()].encode("utf-16-le")) // 2)
            tokens.append(token.group())
        position += len(line.encode("utf-16-le")) // 2 + 1
    if tokens != [word["text"] for word in legacy]:
        raise ValueError("Prepared lyrics differ from the legacy draft.")
    plan = json.loads(subprocess.check_output([binary, "lyrics", "--lyrics", lyric_file, "--espeak", espeak]))
    groups = {}
    for line in plan["source"]["lines"]:
        for unit in line["words"]:
            r = unit["range"]
            index = bisect_right(offsets, r["start"]) - 1
            if index < 0 or r["start"] + r["length"] >= offsets[index] + len(tokens[index].encode("utf-16-le")) // 2 + 1:
                raise ValueError("Swift token crosses a legacy word boundary.")
            groups.setdefault(index, []).append(f"{r['start']}:{r['length']}")
    if len(set(key for ids in groups.values() for key in ids)) != len(plan["pronunciations"]):
        raise ValueError("Pronunciation and lyric indices disagree.")
    overrides = {item["wordID"]: {"language": item["language"], "variants": item["variants"]}
                 for item in plan["pronunciations"]}
    dump(scratch / "pronunciations.json", overrides)
    return groups


def baseline_ranges(rows):
    return {i: (w["start"], w["end"]) for i, w in enumerate(rows)
            if w.get("timing_reliable", True) and w["start"] < w["end"]}


def measure(reference, predicted):
    errors = {i: tuple((p - r) * 1000 for p, r in zip(predicted[i], time))
              for i, time in reference.items() if i in predicted}
    return errors


def summarize(errors, total):
    def timings(vals):
        raw = np.array(vals)
        absolute = abs(raw)
        return {"medianBiasMs": float(np.median(raw)), "medianAbsoluteMs": float(np.median(absolute)),
                "meanAbsoluteMs": float(np.mean(absolute)),
                **{f"p{n}AbsoluteMs": float(np.percentile(absolute, n)) for n in (90, 95, 99)},
                **{f"within{n}ms": int((absolute <= n).sum()) for n in (20, 50, 100)},
                "over500ms": int((absolute > 500).sum()), "over1s": int((absolute > 1000).sum()),
                "over2s": int((absolute > 2000).sum()),
                "over10s": int((absolute > 10000).sum())} if len(raw) else None

    return {"reference": total, "placed": len(errors),
            "onset": timings([item[0] for item in errors.values()]),
            "offset": timings([item[1] for item in errors.values()])}


def predicted_ranges(report, groups, exclude_flagged=False):
    selected = {}
    for line in report["lines"]:
        for word in line["words"]:
            if exclude_flagged and word["review"]:
                continue
            spans = [phone["span"] for syllable in word["syllables"] for phone in syllable["phones"]
                     if phone.get("span")]
            if spans:
                selected[word["id"]] = min(p["start"] for p in spans), max(p["end"] for p in spans)
    rate = report["sampleRate"]
    result = {}
    for index, ids in groups.items():
        if all(key in selected for key in ids):
            result[index] = (min(selected[key][0] for key in ids) / rate, max(selected[key][1] for key in ids) / rate)
    return result


def compare_audio(session, labels, binary, audio, mix, clean_lines, legacy, groups, reference, scratch, rerun,
                  capture=None):
    print(f"  {audio.name}: preparing comparison", file=sys.stderr, flush=True)
    signal = read_pcm(audio)
    end = len(signal) / RATE
    if any(not (0 <= lo < hi <= end) for lo, hi in reference.values()):
        raise ValueError("A manual timing interval is outside the comparison audio.")
    ranges = {"archived": baseline_ranges(legacy)} if legacy is not None else {}
    seconds = {}
    transcript = []
    if rerun:
        start = perf_counter()
        transcript = transcribe.transcribe(str(audio), ffmpeg="ffmpeg")
        reconciled, _ = lyrics_align.corrected_json(transcript, clean_lines)
        ranges["sameAudioASR"] = baseline_ranges(words(reconciled))
        seconds["sameAudioASR"] = perf_counter() - start
    available = ranges["sameAudioASR"] if rerun else ranges["archived"]
    # The reference manual timings are held out. Only automatic ASR can hint the alignment.
    dump(scratch / "anchors.json", {ids[0]: {"sample": round(available[i][0] * RATE), "weight": 0.6}
                                 for i, ids in groups.items() if i in available and 0 <= available[i][0] < end})
    if capture:
        capture.mkdir(parents=True)
        dump(capture / "context.json", {"groups": groups, "reference": reference, "audio": str(audio),
                                        "mix": str(mix), "archived": ranges.get("archived", {})})
        for name in ("expected.txt", "pronunciations.json", "anchors.json"):
            shutil.copyfile(scratch / name, capture / name)
        dump(capture / "ranged-anchors.json", {
            ids[0]: {"sample": round(available[i][0] * RATE), "endSample": round(available[i][1] * RATE), "weight": 0.6}
            for i, ids in groups.items() if i in available and 0 <= available[i][0] < available[i][1] <= end
        })
        if rerun:
            dump(capture / "asr-words.json", [
                {"text": word["text"],
                 "span": {"start": round(word["start"] * RATE), "end": round(word["end"] * RATE)}}
                for word in transcript if 0 <= word["start"] < word["end"] <= end
            ])
    evidence = scratch / "evidence.json"
    seconds["inference"], _ = export_evidence(session, labels, signal, evidence)
    for name in ("acoustic", "anchored"):
        dest = scratch / f"{name}.json"
        command = [binary, "align", "--lyrics", scratch / "expected.txt", "--overrides", scratch / "pronunciations.json",
                   "--evidence", evidence, "--output", dest]
        if name == "anchored":
            command += ["--anchors", scratch / "anchors.json"]
        start = perf_counter()
        subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
        seconds[name] = perf_counter() - start
        report = json.loads(dest.read_text())
        ranges[name] = predicted_ranges(report, groups)
        ranges[f"{name}Unflagged"] = predicted_ranges(report, groups, exclude_flagged=True)
    dest = scratch / "refined.json"
    cmd = [binary, "refine", "--report", scratch / "anchored.json", "--audio", mix, "--output", dest]
    if audio != mix:
        cmd += ["--stem", audio]
    start = perf_counter()
    subprocess.run(cmd, check=True)
    seconds["refined"] = perf_counter() - start
    ranges["refined"] = predicted_ranges(json.loads(dest.read_text()), groups)
    errors = {method: measure(reference, spans) for method, spans in ranges.items()}
    if capture:
        dump(capture / "errors.json", {"methods": errors, "seconds": seconds})
        shutil.move(evidence, capture / "evidence.json")
    else:
        evidence.unlink()
    for name in ("acoustic", "anchored", "refined"):
        source = scratch / f"{name}.json"
        if capture:
            shutil.move(source, capture / source.name)
        else:
            source.unlink()
    return errors, seconds


def run_speech(args, session, labels):
    source = json.loads(args.speech_reference.read_text())
    refs = source["words"]
    lines = source["source"].splitlines()
    tokens = [{"text": token} for line in lines for token in line.split()]
    if source["sampleRate"] <= 0 or len(refs) != len(tokens):
        raise ValueError("The Voice Forge reference does not match the spoken text.")
    reference = {i: (w["start"] / source["sampleRate"], w["end"] / source["sampleRate"])
                 for i, w in enumerate(refs)}
    signal = read_pcm(args.speech)
    if abs(len(signal) / RATE - source["sampleCount"] / source["sampleRate"]) > 1 / RATE:
        raise ValueError("The Voice Forge reference and audio have different durations.")
    with tempfile.TemporaryDirectory(prefix="protoke-voice-bench-") as folder:
        scratch = Path(folder)
        groups = prepare_lyrics(args.binary, lines, tokens, scratch, args.espeak)
        scores, seconds = compare_audio(session, labels, args.binary, args.speech, args.speech, lines, None,
                                       groups, reference, scratch, True)
    shared = scores["sameAudioASR"].keys() & scores["anchored"].keys()
    # Check first-word entrances against the waveform as well as against the
    # model's timing schedule. Use the centre of the first 5 ms RMS window
    # above -50 dBFS, within each independently rendered phrase.
    entrances = {}
    window = RATE // 200
    gate = 10 ** (-50 / 20)
    for phrase in source.get("phrases", []):
        first = phrase["firstWord"]
        start = round(phrase["start"] * RATE / source["sampleRate"])
        end = round(phrase["end"] * RATE / source["sampleRate"])
        if first not in reference or not 0 <= start < end <= len(signal) or end - start < window:
            raise ValueError("A Voice Forge phrase range is outside the authorised reference.")
        power = np.convolve(signal[start:end] ** 2, np.ones(window) / window, "valid")
        passing = np.flatnonzero(power >= gate ** 2)
        if len(passing):
            entrances[first] = (start + int(passing[0]) + window // 2) / RATE
    entrance_stats = {}
    for method, errors in scores.items():
        signed = {i: (errors[i][0] + (reference[i][0] - audible) * 1000, 0)
                  for i, audible in entrances.items() if i in errors}
        entrance_stats[method] = {"reference": len(entrances), "placed": len(signed),
                                  "onset": summarize(signed, len(entrances))["onset"]}
    return {"reference": "Voice Forge Piper synthesis frames",
            "audioSeconds": source["sampleCount"] / source["sampleRate"],
            "asrEngine": transcribe.resolve().name,
            "seconds": seconds,
            "waveformPhraseEntrances": entrance_stats,
            "metrics": {key: summarize(values, len(reference)) for key, values in scores.items()},
            "paired": {key: summarize({word: scores[key][word] for word in shared}, len(shared))
                       for key in ("sameAudioASR", "anchored")}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--projects", type=Path)
    source.add_argument("--speech", type=Path, help="Local WAV from voice_forge_benchmark_fixture.swift.")
    parser.add_argument("--speech-reference", type=Path)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--vocab", required=True, type=Path)
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--espeak", required=True, type=Path)
    parser.add_argument("--same-audio-asr", action="store_true", help="Rerun the cached default ASR on both inputs.")
    parser.add_argument("--stems-only", action="store_true")
    parser.add_argument("--capture", type=Path, help="New private directory for baseline reports, ASR and posteriors.")
    parser.add_argument("--song", action="append", help="Optional exact filename stem. Repeat for multiple tracks.")
    args = parser.parse_args()
    args.binary, args.espeak = args.binary.resolve(), args.espeak.resolve()
    os.environ["HF_HUB_OFFLINE"] = "1"
    if args.speech:
        if not args.speech_reference:
            parser.error("--speech requires --speech-reference")
        with redirect_stdout(sys.stderr):
            session, labels = load_ipa_model(args.model, args.vocab)
            result = run_speech(args, session, labels)
        print(json.dumps(result, indent=2))
        return
    files = sorted(a for a in args.projects.resolve().glob("*.wav")
                   if a.with_suffix(".sync.json").is_file() and (not args.song or a.stem in args.song))
    if not files:
        parser.error("no WAV files with Sync timing sidecars were found")
    if args.capture:
        args.capture.mkdir(mode=0o700)
    session, labels = load_ipa_model(args.model, args.vocab)
    per_song, pooled, paired, totals = [], {}, {}, {}
    for audio in files:
        clean_lines, legacy, reference = load_project(audio)
        job = {"id": "benchmark", "log": []}
        # Use the same model, cache identity and fallback as the Mac studio.
        with redirect_stdout(sys.stderr):
            stem = track_assets.find_vocal_stem(audio) or app.vocal_stem_for(
                job, str(audio), {"separateVocals": True, "separationQuality": "fast", "keepVocalStem": False})
        if not stem:
            raise RuntimeError(f"No isolated vocal was available for {audio.name}.")
        inputs = {"stem": Path(stem)}
        if not args.stems_only:
            inputs["mix"] = audio
        record = {"song": audio.stem, "manualWords": len(reference), "inputs": {}}
        with tempfile.TemporaryDirectory(prefix="protoke-project-bench-") as folder:
            scratch = Path(folder)
            groups = prepare_lyrics(args.binary, clean_lines, legacy, scratch, args.espeak)
            for name, recording in inputs.items():
                with redirect_stdout(sys.stderr):
                    destination = args.capture / audio.stem / name if args.capture else None
                    scores, elapsed = compare_audio(session, labels, args.binary, recording, audio, clean_lines,
                                                    legacy, groups, reference, scratch, args.same_audio_asr, destination)
                comparator = "sameAudioASR" if args.same_audio_asr else "archived"
                totals[name] = totals.get(name, 0) + len(reference)
                record["inputs"][name] = {
                    "seconds": elapsed,
                    "metrics": {key: summarize(values, len(reference)) for key, values in scores.items()},
                    "recoveredOnsetWithin100ms": sum(i not in scores[comparator] and abs(e[0]) <= 100
                                                   for i, e in scores["anchored"].items()),
                }
                for method, values in scores.items():
                    pooled.setdefault(name, {}).setdefault(method, {}).update(
                        {(audio.stem, i): error for i, error in values.items()})
                shared = scores[comparator].keys() & scores["anchored"].keys()
                for method in (comparator, "anchored"):
                    paired.setdefault(name, {}).setdefault(method, {}).update(
                        {(audio.stem, i): scores[method][i] for i in shared})
        per_song.append(record)
        print(f"Finished {audio.name}", file=sys.stderr, flush=True)
    result = {"tracks": per_song,
              "aggregate": {name: {key: summarize(values, totals[name]) for key, values in methods.items()}
                            for name, methods in pooled.items()},
              "paired": {name: {key: summarize(values, len(values)) for key, values in methods.items()}
                         for name, methods in paired.items()}}
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
