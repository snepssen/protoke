#!/usr/bin/env python3
"""Offline Core ML plumbing check. Requires coremltools and a built protokealign."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import wave

import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np


def write_wav(path, rate, spans):
    pcm = np.zeros((3 * rate, 2), dtype="<i2")
    for start, end, amplitude in spans:
        pcm[round(start * rate):round(end * rate)] = amplitude
    with wave.open(str(path), "wb") as file:
        file.setnchannels(2)
        file.setsampwidth(2)
        file.setframerate(rate)
        file.writeframes(pcm.tobytes())


def check(binary, folder):
    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 32000))], opset_version=ct.target.macOS14)
    def synthetic_logits(pcm):
        bins = mb.reshape(x=pcm, shape=[100, 320])
        mean = mb.reduce_mean(x=bins, axes=[1], keep_dims=True)
        positive = mb.mul(x=mean, y=12.0)
        negative = mb.mul(x=positive, y=-1.0)
        blank = mb.fill(shape=[100, 1], value=1.0)
        return mb.concat(values=[blank, positive, negative], axis=1, name="logits")

    model = folder / "test.mlpackage"
    ct.convert(synthetic_logits, minimum_deployment_target=ct.target.macOS14,
               compute_precision=ct.precision.FLOAT32).save(str(model))
    digest = subprocess.check_output([binary, "digest", "--model", model], text=True).strip()
    manifest = folder / "manifest.json"
    values = {
        "version": 1, "model": {"id": "test", "revision": "1", "license": "MIT", "tokenKind": "phoneme", "languages": []},
        "modelSHA256": digest, "input": "pcm", "output": "logits", "sampleRate": 16000, "windowSamples": 32000,
        "contextSamples": 3200, "firstBinSample": 0, "hop": 320, "normalize": False, "labels": ["<blank>", "s", "a"],
        "blankIndex": 0,
    }
    manifest.write_text(json.dumps(values))
    write_wav(folder / "mix.wav", 48000, [])
    write_wav(folder / "stem.wav", 44100, [(0.4, 0.56, 24000), (1.45, 1.7, -24000)])
    lyrics = folder / "lyrics.txt"
    lyrics.write_text("ss aa")
    overrides = folder / "overrides.json"
    overrides.write_text(json.dumps({
        key: {"variants": [{"syllables": [{"phones": [{"symbol": symbol, "display": []}]}]}]}
        for key, symbol in {"0:2": "s", "3:2": "a"}.items()
    }))
    command = [binary, "align", "--audio", folder / "mix.wav", "--stem", folder / "stem.wav", "--stem-offset", "0.2",
               "--lyrics", lyrics, "--overrides", overrides, "--model", model, "--manifest", manifest,
               "--cache", folder / "cache"]
    capture = subprocess.run(command, capture_output=True, text=True)
    if capture.returncode:
        raise RuntimeError(capture.stderr)
    report = json.loads(capture.stdout)
    spans = [unit["syllables"][0]["phones"][0]["span"] for unit in report["lines"][0]["words"]]
    for span, expected in zip(spans, [(9600, 12160), (26400, 30400)]):
        assert abs(span["start"] - expected[0]) <= 320 and abs(span["end"] - expected[1]) <= 320, spans
    assert "cache miss" in capture.stderr, capture.stderr
    lyrics.write_text("SS aa")
    cached = subprocess.run(command, capture_output=True, text=True, check=True)
    assert "cache hit" in cached.stderr and json.loads(cached.stdout)["lyrics"]["text"] == "SS aa", cached.stderr
    values["modelSHA256"] = "0" * 64
    manifest.write_text(json.dumps(values))
    failure = subprocess.run(command, capture_output=True, text=True)
    assert failure.returncode and "checksum differs" in failure.stderr, failure.stderr
    print(f"Native Core ML windows, stereo resampling, stem offset, cache reuse and integrity verified: {spans}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="protoke-coreml-") as folder:
        check(args.binary.resolve(), Path(folder))


if __name__ == "__main__":
    main()
