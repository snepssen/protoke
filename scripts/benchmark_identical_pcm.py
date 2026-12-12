#!/usr/bin/env python3
"""Compare native and research ONNX on byte-identical IPA input windows."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
from time import perf_counter
import unicodedata

import numpy as np
import onnxruntime as ort

from benchmark_phonetics import FIRST_BIN, HOP, RATE, REVISION, dump, read_pcm


def sha(data):
    return hashlib.sha256(data).hexdigest()


def windows_for(signal):
    core, context = 12 * RATE, 2 * RATE
    blocks, origins = [], []
    for start in range(0, len(signal), core):
        origin = start - context
        block = np.zeros(core + context * 2, dtype="<f4")
        left, right = max(0, origin), min(len(signal), origin + len(block))
        audio = signal[left:right]
        block[left - origin:right - origin] = (audio - audio.mean()) / np.sqrt(audio.var() + 1e-7)
        blocks.append(block)
        origins.append(origin)
    return np.stack(blocks), origins


def python_inference(model, windows, optimization, threads):
    options = ort.SessionOptions()
    options.intra_op_num_threads = threads
    options.graph_optimization_level = (ort.GraphOptimizationLevel.ORT_ENABLE_ALL if optimization == "all"
                                        else ort.GraphOptimizationLevel.ORT_DISABLE_ALL)
    runtime = ort.InferenceSession(str(model), sess_options=options, providers=["CPUExecutionProvider"])
    start = perf_counter()
    result = np.stack([runtime.run(["logits"], {"input_values": block[None, :]})[0][0] for block in windows])
    return result, perf_counter() - start


def measure(a, b):
    assert a.shape == b.shape
    delta = abs(a - b)
    aa = np.exp(a - a.max(axis=-1, keepdims=True))
    bb = np.exp(b - b.max(axis=-1, keepdims=True))
    aa /= aa.sum(axis=-1, keepdims=True)
    bb /= bb.sum(axis=-1, keepdims=True)
    return {"frames": int(np.prod(a.shape[:-1])), "differentTopLabels": int((a.argmax(-1) != b.argmax(-1)).sum()),
            "meanAbsoluteLogitDifference": float(delta.mean()), "p95AbsoluteLogitDifference": float(np.percentile(delta, 95)),
            "maximumAbsoluteLogitDifference": float(delta.max()),
            "meanPosteriorTotalVariation": float(abs(aa-bb).sum(axis=-1).mean() / 2),
            "maximumBlankDifference": float(abs(aa[..., 0] - bb[..., 0]).max())}


def evidence(blocks, origins, signal, inventory):
    stitched = []
    for scores, origin in zip(blocks, origins):
        t = origin + FIRST_BIN + np.arange(len(scores)) * HOP
        lo = origin + 2 * RATE
        stitched.append(scores[(lo <= t) & (t < min(len(signal), lo + 12 * RATE))])
    scores = np.concatenate(stitched)
    logits = scores - scores.max(axis=1, keepdims=True)
    logits -= np.log(np.exp(logits).sum(axis=1, keepdims=True))
    labels = list(dict.fromkeys(unicodedata.normalize("NFC", x) for x in inventory))
    combined = np.full((len(scores), len(labels)), -np.inf, dtype=np.float32)
    for i, label in enumerate(inventory):
        col = labels.index(unicodedata.normalize("NFC", label))
        combined[:, col] = np.logaddexp(combined[:, col], logits[:, i])
    return {"model": {"id": "wav2vec2-lv-60-espeak-cv-ft-int8", "revision": REVISION,
                      "license": "Apache-2.0", "tokenKind": "phoneme", "languages": []},
            "sampleRate": RATE, "sampleCount": len(signal), "firstFrameSample": FIRST_BIN, "frameHop": HOP,
            "blankIndex": 0, "labels": labels, "logProbabilities": combined.clip(-1000, 0).ravel().tolist()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("binary", "probe", "model", "vocab", "output"):
        parser.add_argument(f"--{flag}", type=Path, required=True)
    parser.add_argument("case", nargs="+", type=Path, help="Prepared Voice Forge fixture directories with timing hints.")
    args = parser.parse_args()
    args.output.mkdir()
    vocab = json.loads(args.vocab.read_bytes())
    inventory = sorted(vocab, key=vocab.__getitem__)
    results = {}
    for case in args.case:
        audio = Path(json.loads((case/"context.json").read_bytes())["audio"])
        signal = read_pcm(audio)
        windows, origins = windows_for(signal)
        out = args.output / case.name
        out.mkdir()
        packed = out / "windows.f32"
        packed.write_bytes(windows.tobytes())
        hashes = [sha(block.tobytes()) for block in windows]
        results[case.name] = {"pcmSHA256": sha(signal.tobytes()), "samples": len(signal), "windowSHA256": hashes,
                             "windowSamples": windows.shape[1], "origins": origins, "pythonRuntime": ort.__version__}
        values = results[case.name]
        all_logits = {}
        for optimization, threads in (("all", 4), ("none", 4), ("all", 1)):
            name = f"{optimization}-{threads}"
            expected, elapsed = python_inference(args.model, windows, optimization, threads)
            native = out / f"native-{name}.f32"
            completed = subprocess.run([args.probe, args.model, packed, native, str(windows.shape[1]), str(threads), optimization],
                                       check=True, text=True, capture_output=True)
            metadata = json.loads(completed.stdout)
            assert hashes == metadata["inputSHA256"]
            assert metadata["outputShapes"] == [[1, *expected.shape[1:]]] * expected.shape[0]
            actual = np.fromfile(native, dtype="<f4").reshape(expected.shape)
            values[name] = {**measure(expected, actual), "native": metadata, "pythonSeconds": elapsed}
            all_logits[name] = (expected, actual)
        for kind, i in (("python", 0), ("native", 1)):
            values[f"{kind}OptimisationAblation"] = measure(all_logits["all-4"][i], all_logits["none-4"][i])
            values[f"{kind}ThreadAblation"] = measure(all_logits["all-4"][i], all_logits["all-1"][i])
        reports = []
        for kind, logits in zip(("python", "native"), all_logits["all-4"]):
            source = out / f"{kind}-posteriors.json"
            dump(source, evidence(logits, origins, signal, inventory))
            for attempt in range(2 if kind == "python" else 1):
                path = out / f"{kind}-{attempt}.json"
                subprocess.run([args.binary, "align", "--mode", "hybrid", "--lyrics", case/"expected.txt",
                                "--overrides", case/"pronunciations.json", "--evidence", source,
                                "--anchors", case/"ranged-anchors.json", "--output", path], check=True)
                reports.append(path.read_bytes())
        values["identicalPosteriorsRepeatReportSHA256"] = [sha(x) for x in reports[:2]]
        a, b = [json.loads(x)["performance"]["words"] for x in (reports[0], reports[-1])]
        values["downstream"] = {key: sum(x.get(key, {}).get("span") != y.get(key, {}).get("span") for x,y in zip(a,b))
                               for key in ("proposed", "accepted")}
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
