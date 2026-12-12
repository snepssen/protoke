#!/usr/bin/env python3
"""Evaluate IPA posteriors against manually marked NUS-48E phone intervals.

Research only. Requires local NUS audio/annotations, NumPy, ONNX Runtime, FFmpeg
and the Swift protokealign executable. Temporary case files are removed on exit.
No assets are fetched and no audio or annotations are redistributed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import resource
import subprocess
import tempfile
from time import perf_counter
import unicodedata
import wave

import numpy as np
import onnxruntime as ort

RATE = 16000
HOP = 320
FIRST_BIN = 40
REVISION = "0c57084ff1713c6ab2edd62ff710176c705f2a27"
MODEL_SHA = "3d1479b5c70836645a4310902479f7f7e8bbc8c16c58745d918804f4f6f9d120"
# Canonical ARPAbet-to-IPA proxies. These are benchmark inputs, separate from G2P.
IPA = {
    "aa": "ɑ", "ae": "æ", "ah": "ʌ", "ao": "ɔ", "aw": "aʊ", "ay": "aɪ",
    "b": "b", "ch": "tʃ", "d": "d", "dh": "ð", "eh": "ɛ", "er": "ɚ",
    "ey": "eɪ", "f": "f", "g": "ɡ", "hh": "h", "ih": "ɪ", "iy": "i",
    "jh": "dʒ", "k": "k", "l": "l", "m": "m", "n": "n", "ng": "ŋ",
    "ow": "oʊ", "oy": "ɔɪ", "p": "p", "r": "ɹ", "s": "s", "sh": "ʃ",
    "t": "t", "th": "θ", "uh": "ʊ", "uw": "u", "v": "v", "w": "w",
    "y": "j", "z": "z", "zh": "ʒ",
}


def dump(path, payload):
    with path.open("w", encoding="utf-8") as file:
        json.dump(payload, file, ensure_ascii=False, separators=(",", ":"))


def matrix(session, pcm):
    # Wav2Vec2's convolutions have a 400-sample receptive field and 320-sample
    # stride. Score 12-second central windows with two seconds of overlap per edge.
    core, context = 12 * RATE, 2 * RATE
    result = []
    for start in range(0, len(pcm), core):
        origin = start - context
        end = min(start + core, len(pcm))
        signal = np.zeros(core + context * 2, dtype=np.float32)
        left, right = max(0, origin), min(len(pcm), origin + len(signal))
        span = pcm[left:right]
        signal[left - origin:right - origin] = (span - span.mean()) / np.sqrt(span.var() + 1e-7)
        logits = session.run(["logits"], {"input_values": signal[None, :]})[0][0]
        bins = origin + FIRST_BIN + np.arange(len(logits)) * HOP
        logits = logits[(start <= bins) & (bins < end)].copy()
        logits -= logits.max(axis=1, keepdims=True)
        result.append(logits - np.log(np.exp(logits).sum(axis=1, keepdims=True)))
    return np.concatenate(result)


def read_pcm(audio):
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", audio, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"
    ])
    return np.frombuffer(raw, dtype="<f4")


def export_evidence(session, inventory, signal, destination, exclusive=False):
    start = perf_counter()
    posterior = matrix(session, signal)
    inference_seconds = perf_counter() - start
    labels = list(dict.fromkeys(unicodedata.normalize("NFC", label) for label in inventory))
    combined = np.full((len(posterior), len(labels)), -np.inf, dtype=np.float32)
    for column, label in enumerate(inventory):
        index = labels.index(unicodedata.normalize("NFC", label))
        combined[:, index] = np.logaddexp(combined[:, index], posterior[:, column])
    # Use one encoding pass for the large matrix before opening the destination.
    serialized = json.dumps({
        "model": {"id": "wav2vec2-lv-60-espeak-cv-ft-int8", "revision": REVISION,
                  "license": "Apache-2.0", "tokenKind": "phoneme", "languages": []},
        "sampleRate": RATE, "sampleCount": len(signal), "firstFrameSample": FIRST_BIN, "frameHop": HOP,
        "blankIndex": 0, "labels": labels, "logProbabilities": np.clip(combined, -1000, 0).ravel().tolist(),
    }, ensure_ascii=False, separators=(",", ":"))
    with destination.open("x" if exclusive else "w", encoding="utf-8") as file:
        file.write(serialized)
    return inference_seconds, labels


def run_case(session, inventory, audio, binary, scratch, refine, adaptive=False, articulation=False):
    signal = read_pcm(audio)
    targets, reference = {}, {}
    tokens = []
    for line in audio.with_suffix(".txt").read_text().splitlines():
        if not line.strip():
            continue
        start, end, phone = line.split()
        lo, hi = round(float(start) * RATE), min(len(signal), round(float(end) * RATE))
        if phone in {"sil", "sp", "br", "breath"} or lo >= hi:
            continue
        token = f"p{len(tokens):04d}"
        if len(token) != 5:
            raise ValueError("This benchmark expects fewer than 10,000 phones per recording.")
        key = f"{len(tokens) * 6}:5"
        tokens.append(token)
        targets[key] = {"variants": [{"syllables": [{"phones": [{"symbol": IPA[phone], "display": []}]}]}]}
        reference[f"{key}/0/0"] = {"start": lo, "end": hi}
    inference_seconds, labels = export_evidence(session, inventory, signal, scratch / "evidence.json")
    lyric_file = scratch / "source.txt"
    lyric_file.write_text(" ".join(tokens), encoding="utf-8")
    dump(scratch / "reference.json", reference)
    dump(scratch / "overrides.json", targets)
    report = scratch / "report.json"
    start = perf_counter()
    subprocess.run([binary, "align", "--lyrics", lyric_file, "--overrides", scratch / "overrides.json",
                    "--evidence", scratch / "evidence.json", "--output", report], check=True)
    alignment_seconds = perf_counter() - start
    timing = json.loads(subprocess.check_output([binary, "score", "--report", report,
                                               "--reference", scratch / "reference.json"]))
    if refine:
        refined = scratch / "refined.json"
        start = perf_counter()
        subprocess.run([binary, "refine", "--report", report, "--audio", audio, "--output", refined], check=True)
        timing["refinementSeconds"] = perf_counter() - start
        timing["refined"] = json.loads(subprocess.check_output([binary, "score", "--report", refined,
                                                  "--reference", scratch / "reference.json"]))["acoustic"]
    if adaptive:
        adaptive_path = scratch / "adaptive.json"
        subprocess.run([binary, "refine", "--report", report, "--audio", audio, "--policy", "adaptive", "--output", adaptive_path],
                       check=True)
        timing["adaptive"] = json.loads(subprocess.check_output([binary, "score", "--report", adaptive_path,
                                                   "--reference", scratch / "reference.json"]))["acoustic"]
        duration_bands = [("upTo40ms", 0, 40), ("40to100ms", 40, 100), ("100to250ms", 100, 250), ("over250ms", 250, np.inf)]
        policies = [("baseline", report), ("adaptive", adaptive_path)]
        if articulation:
            release_path = scratch / "articulation.json"
            subprocess.run([binary, "refine", "--report", report, "--audio", audio, "--policy", "articulation", "--output", release_path], check=True)
            policies.append(("articulation", release_path))
            timing["articulation"] = json.loads(subprocess.check_output([binary, "score", "--report", release_path,
                                                   "--reference", scratch / "reference.json"]))["acoustic"]
            duration_bands += [("250to500ms",250,500), ("500to1000ms",500,1000), ("over1000ms",1000,np.inf)]
        timing["annotatedDurationBands"] = {}
        for key, lo, hi in duration_bands:
            subset = {key: p for key, p in reference.items() if lo < (p["end"] - p["start"]) * 1000 / RATE <= hi}
            if not subset:
                continue
            data = scratch / f"{key}.json"
            dump(data, subset)
            timing["annotatedDurationBands"][key] = {label: json.loads(subprocess.check_output(
                [binary, "score", "--report", path, "--reference", data]))["acoustic"]
                for label, path in policies}
    return {"case": f"{audio.parent.name}/{audio.stem}", "audioSeconds": len(signal) / RATE,
            "inferenceSeconds": inference_seconds, "alignmentCommandSeconds": alignment_seconds,
            "phonesOutsideVocabulary": sum(word["variants"][0]["syllables"][0]["phones"][0]["symbol"] not in labels
                                          for word in targets.values()), **timing}


def run_synthetic_word_case(session, inventory, binary, scratch, espeak):
    # Use the same backend functions as preparation and require supplied/cached models.
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import lyrics_align
    import transcribe

    os.environ["HF_HUB_OFFLINE"] = "1"
    source = "Soft winds drift past clear blue water"
    words = source.split()
    cursor, character = RATE, 0
    pieces = [np.zeros(cursor, dtype=np.float32)]
    reference = {}
    for word in words:
        destination = scratch / "spoken-word.wav"
        subprocess.run([espeak, "-v", "en-us", "-w", destination, "--", word], check=True)
        word_pcm = read_pcm(destination)
        # Label the first and last samples above -60 dBFS, including quiet consonants
        # above this floor. This is a generated speech fixture with a defined threshold.
        activity = np.flatnonzero(abs(word_pcm) >= 0.001)
        clip = word_pcm[activity[0]:activity[-1] + 1]
        key = f"{character}:{len(word)}"
        reference[key] = {"start": cursor, "end": cursor + len(clip)}
        pieces.extend((clip, np.zeros(RATE // 4, dtype=np.float32)))
        cursor += len(clip) + RATE // 4
        character += len(word) + 1
    signal = np.concatenate(pieces)
    audio = scratch / "spoken-phrase.wav"
    with wave.open(str(audio), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(np.rint(signal * 32767).astype("<i2").tobytes())
    start = perf_counter()
    transcript = transcribe.transcribe(str(audio), ffmpeg="ffmpeg")
    corrected, _ = lyrics_align.corrected_json(transcript, [source])
    baseline_seconds = perf_counter() - start
    baseline = {}
    anchors = {}
    for key, word in zip(reference, corrected["lines"][0]["words"]):
        lo = round(word["start"] * RATE)
        hi = min(len(signal), round(word["end"] * RATE))
        if word.get("timing_reliable", True) and 0 <= lo < hi:
            baseline[key] = {"start": lo, "end": hi}
            anchors[key] = {"sample": lo, "weight": 0.6}
    inference_seconds, _ = export_evidence(session, inventory, signal, scratch / "evidence.json")
    lyric_file = scratch / "source.txt"
    lyric_file.write_text(source)
    dump(scratch / "reference.json", reference)
    dump(scratch / "baseline.json", baseline)
    dump(scratch / "anchors.json", anchors)
    report = scratch / "report.json"
    start = perf_counter()
    subprocess.run([binary, "align", "--lyrics", lyric_file, "--espeak", espeak, "--anchors", scratch / "anchors.json",
                    "--evidence", scratch / "evidence.json", "--output", report], check=True)
    alignment_seconds = perf_counter() - start
    timing = json.loads(subprocess.check_output([binary, "score", "--report", report, "--level", "word",
        "--reference", scratch / "reference.json", "--baseline", scratch / "baseline.json"]))
    return {"case": "synthetic speech words", "asrEngine": transcribe.resolve().name, "audioSeconds": len(signal) / RATE,
            "asrAndReferenceMatchingSeconds": baseline_seconds, "inferenceSeconds": inference_seconds,
            "alignmentCommandSeconds": alignment_seconds, **timing}


def load_ipa_model(model_path, vocab_path):
    with model_path.open("rb") as model:
        digest = hashlib.sha256()
        for chunk in iter(lambda: model.read(1024 * 1024), b""):
            digest.update(chunk)
        if digest.hexdigest() != MODEL_SHA:
            raise ValueError("unexpected ONNX model digest")
    vocab = json.loads(vocab_path.read_text())
    labels = sorted(vocab, key=vocab.__getitem__)
    if [vocab[label] for label in labels] != list(range(392)) or labels[0] != "<pad>":
        raise ValueError("unexpected vocabulary layout")
    options = ort.SessionOptions()
    options.intra_op_num_threads = 4
    session = ort.InferenceSession(str(model_path), sess_options=options, providers=["CPUExecutionProvider"])
    return session, labels


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--vocab", required=True, type=Path)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--synthetic-with-espeak", type=Path, help="Compare generated speech to Protoke's cached local ASR.")
    parser.add_argument("--refine", action="store_true", help="Score the separate spectral pass on the annotated recordings.")
    parser.add_argument("--adaptive", action="store_true", help="Score adaptive spectral refinement and annotated duration bands.")
    parser.add_argument("--articulation", action="store_true", help="Compare tracked releases on annotated phone intervals.")
    parser.add_argument("--export", type=Path, help="Export posteriors for one local audio file.")
    parser.add_argument("--output", type=Path, help="Destination for --export. The file must not exist.")
    parser.add_argument("audio", nargs="*", type=Path)
    args = parser.parse_args()
    if args.export:
        if not args.output or args.output.exists() or args.audio or args.synthetic_with_espeak or args.refine or args.adaptive or args.articulation:
            parser.error("--export requires a new --output and runs separately from benchmarks")
    elif not args.binary or (not args.audio and not args.synthetic_with_espeak) or args.output:
        parser.error("supply --binary and NUS audio or --synthetic-with-espeak")
    try:
        session, labels = load_ipa_model(args.model, args.vocab)
    except ValueError as exc:
        parser.error(str(exc))
    if args.export:
        seconds, _ = export_evidence(session, labels, read_pcm(args.export), args.output, exclusive=True)
        print(f"Exported acoustic evidence after {seconds:.3f} s inference to {args.output}")
        return
    measurements = []
    for audio in args.audio:
        with tempfile.TemporaryDirectory(prefix="protoke-phones-") as folder:
            measurements.append(run_case(session, labels, audio, args.binary.resolve(), Path(folder), args.refine,
                                         args.adaptive or args.articulation, args.articulation))
    if args.synthetic_with_espeak:
        with tempfile.TemporaryDirectory(prefix="protoke-phones-") as folder:
            measurements.append(run_synthetic_word_case(session, labels, args.binary.resolve(), Path(folder),
                                                        args.synthetic_with_espeak))
    print(json.dumps({"cases": measurements, "runnerPeakRSS": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                      "rssUnit": "bytes on macOS, KiB on Linux"}, indent=2))


if __name__ == "__main__":
    main()
