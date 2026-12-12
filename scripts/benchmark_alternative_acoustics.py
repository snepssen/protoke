#!/usr/bin/env python3
"""Score numbered TIFA TextGrids or compare Allophant on the same local phone labels."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
from time import perf_counter
from xml.etree import ElementTree

import numpy as np

# Explicit experiment mapping. The corpus labels are ARPAbet. Some English
# output inventory variants use different IPA detail for the same contrast.
PHONETIC = dict(zip("aa ae ah ao aw ay b ch d dh eh er ey f g hh ih iy jh k l m n ng ow oy p r s sh t th uh uw v w y z zh".split(),
                    "ɑ æ ʌ ɔ aʊ aɪ b tʃ d ð ɛ ɚ eɪ f ɡ h ɪ i dʒ k l m n ŋ oʊ ɔɪ p ɹ s ʃ t θ ʊ u v w j z ʒ".split()))
ALLOPHANT = {"tʃ":"t̠ʃ", "dʒ":"d̠ʒ", "ɚ":"ɚː", "eɪ":"eɪ̯", "i":"iɪ", "u":"uː"}


def metrics(reference, placement):
    keys = reference.keys() & placement.keys()
    result = {"reference": len(reference), "placed": len(keys)}
    for i, boundary in enumerate(("onset", "offset")):
        delta = np.asarray([(placement[j][i] - reference[j][i]) * 1000 for j in sorted(keys)])
        absolute = abs(delta)
        result[boundary] = ({"medianMs": float(np.median(absolute)), "meanMs": float(absolute.mean()),
                             "medianSignedMs": float(np.median(delta)),
                             **{f"p{n}Ms": float(np.percentile(absolute,n)) for n in (90,95,99)},
                             **{f"over{n}ms": int((absolute > n).sum()) for n in (500,1000,2000,10000)}}
                            if len(keys) else None)
    return result


def reference_file(path):
    return [(float(a),float(b),label) for row in path.read_text().splitlines() if row.strip() for a,b,label in [row.split()]]


def tifa_ranges(path):
    tiers = re.split(r"\n\s*item \[\d+\]:", path.read_text())
    text = next(tier for tier in tiers if 'name = "texts"' in tier)
    return {int(i):(float(lo),float(hi)) for lo,hi,i in re.findall(
        r'\bxmin\s*=\s*([\d.]+)\s+xmax\s*=\s*([\d.]+)\s+text\s*=\s*"p(\d+)"', text)}


def prepare_tifa(output, audio_files):
    stems = [audio.stem for audio in audio_files]
    if len(set(stems)) != len(stems):
        raise ValueError("TIFA input clips need unique basenames.")
    documents = {}
    for audio in audio_files:
        rows = reference_file(audio.with_suffix(".txt"))
        unknown = set(phone for _, _, phone in rows) - PHONETIC.keys()
        if unknown:
            raise ValueError(f"{audio.name} has unmapped TIFA phones: {', '.join(sorted(unknown))}")
        scope = ElementTree.Element("scope", language="en")
        for i, (_, _, phone) in enumerate(rows):
            ElementTree.SubElement(scope, "word", text=f"p{i:04}", phonemes=phone)
        documents[audio] = ElementTree.tostring(scope, encoding="unicode")
    output.mkdir()
    for audio, document in documents.items():
        shutil.copyfile(audio, output / audio.name)
        (output / audio.with_suffix(".pfml").name).write_text(document, encoding="utf-8")


def read_pcm(audio):
    return np.frombuffer(subprocess.check_output(["ffmpeg", "-v", "error", "-i", audio, "-ac", "1", "-ar", "16000", "-f", "f32le", "-"]), dtype="<f4")


def dump(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False))


def allophant_cases(args, results):
    import torch
    from allophant.dataset_processing import Batch
    from allophant.estimator import Estimator

    torch.set_num_threads(4)
    model, lexicon = Estimator.restore(args.allophant, device="cpu")
    if model.sample_rate != 16000:
        raise ValueError("The research adapter expects Allophant's 16 kHz XLS-R encoder.")
    inventory = lexicon.phoneme_inventory("en")
    # Share label identities with the IPA benchmark after explicit aliasing.
    wanted = {ALLOPHANT.get(phone, phone): phone for phone in PHONETIC.values()}
    output_symbols = ["<blank>", *(wanted.get(p, p) for p in inventory)]
    if len(set(output_symbols)) != len(output_symbols):
        raise ValueError("Phone aliasing merged distinct model output columns.")
    matrices = lexicon.composition_feature_matrix(inventory)
    for audio in args.audio:
        signal = read_pcm(audio)
        root = args.output / audio.stem
        root.mkdir()
        begin = perf_counter()
        output = model.predict(Batch(torch.from_numpy(signal.copy()).unsqueeze(0), torch.tensor([len(signal)]),
                                     torch.zeros(1, dtype=torch.long)), matrices)
        infer_seconds = perf_counter() - begin
        length = int(output.lengths[0])
        raw = output.outputs["phoneme"][:length, 0].cpu().numpy()
        if raw.shape != (length, len(output_symbols)) or length != (len(signal)-400)//320+1:
            raise ValueError("Unexpected XLS-R convolution frame grid.")
        for key in ("periodicGlottalSource", "nasal", "continuant", "syllabic"):
            np.save(root / f"{key}.npy", output.outputs[key][:length, 0].cpu().numpy(), allow_pickle=False)
        evidence = root / "allophant.json"
        dump(evidence, {"model":{"id":"allophant-multitask", "revision":"ad69d315e4c42991cb3faecd294476515195237d",
                                "license":"Apache-2.0", "languages":["en"], "tokenKind":"phoneme"},
                        "sampleRate":16000,"sampleCount":len(signal),"firstFrameSample":40,"frameHop":320,
                        "labels":output_symbols,"blankIndex":0,"logProbabilities":raw.clip(-1000,0).ravel().tolist()})
        rows = reference_file(audio.with_suffix(".txt"))
        overrides, ref, indices = {}, {}, {}
        labels = [f"p{i:04}" for i in range(len(rows))]
        for i, (start,end,phone) in enumerate(rows):
            key = f"{i*6}:5"
            indices[key] = i
            ref[i] = (start,end)
            ipa = PHONETIC.get(phone, f"unsupported/{phone}")
            overrides[key] = {"variants":[{"syllables":[{"phones":[{"symbol":ipa, "display":[]}]}]}]}
        source, pronunciations = root/"lyrics.txt", root/"pronunciations.json"
        source.write_text(" ".join(labels))
        dump(pronunciations, overrides)
        command = [args.binary, "align", "--lyrics", source, "--overrides", pronunciations, "--evidence", evidence]
        report = root/"alignment.json"
        subprocess.run([*command, "--output", report], check=True)
        refined = root/"articulation.json"
        subprocess.run([args.binary, "refine", "--report", report, "--audio", audio, "--policy", "articulation", "--output", refined], check=True)
        values = results.setdefault(audio.stem, {})
        values["allophantInferenceSeconds"] = infer_seconds
        values["allophantUnsupportedReferencePhones"] = sorted({phone for _,_,phone in rows if PHONETIC.get(phone) not in output_symbols})
        for name, f in (("allophant", report), ("allophantAndArticulation", refined)):
            data = json.loads(f.read_bytes())
            segments = {indices[w["id"]]:(p["span"]["start"]/16000,p["span"]["end"]/16000)
                        for line in data["lines"] for w in line["words"] for s in w["syllables"] for p in s["phones"] if "span" in p}
            values[name] = metrics(ref, segments)
            values[f"{name}RangeByReferenceIndex"] = segments


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare-tifa", type=Path, help="Stage audio and phone order as TIFA PFML without reference times.")
    parser.add_argument("--tifa", type=Path)
    parser.add_argument("--allophant", type=Path)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("audio", nargs="+", type=Path)
    args = parser.parse_args()
    if args.prepare_tifa:
        prepare_tifa(args.prepare_tifa, args.audio)
    if not (args.tifa or args.allophant):
        if not args.prepare_tifa:
            parser.error("Choose --prepare-tifa, --tifa, or --allophant.")
        return
    results = {}
    if args.tifa:
        for audio in args.audio:
            ref = {i:(a,b) for i,(a,b,_) in enumerate(reference_file(audio.with_suffix(".txt")))}
            ranges = tifa_ranges(args.tifa/(audio.stem+".TextGrid"))
            results[audio.stem] = {"tifa": metrics(ref,ranges), "tifaRangeByReferenceIndex":ranges}
    if args.allophant:
        if not (args.output and args.binary):
            parser.error("--allophant requires --binary and --output")
        args.output.mkdir()
        allophant_cases(args, results)
    print(json.dumps(results,indent=2))


if __name__ == "__main__":
    main()
