"""Compare the native voice separator with the Python one, on the same songs.

    python scripts/separation_oracle.py --tool PROTOKE --library LIBONNXRUNTIME --models FOLDER --work FOLDER SONG[=VOCAL_STEM]...

Prints, per song: how far the native voice is from python-audio-separator's (the same MDX-Net
model), and, given the song's real vocal stem, how close each separator gets to it (SI-SDR in dB,
higher is better). Demucs is the service's fast choice. Results in the work folder are reused.
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import soundfile

REFERENCE = """
import sys, logging
from audio_separator.separator import Separator
s = Separator(output_dir=sys.argv[3], output_format="WAV", log_level=logging.ERROR, model_file_dir=sys.argv[2], normalization_threshold=float(sys.argv[6]))
s.load_model(model_filename=sys.argv[4])
s.separate(sys.argv[1], custom_output_names={"Vocals": sys.argv[5], "Instrumental": sys.argv[5] + "-other", "Drums": "d", "Bass": "b", "Other": "o"})
"""


def read(path, rate=44100):
    audio, found = soundfile.read(path, dtype="float32", always_2d=True)
    assert found == rate, (path, found)
    return audio if audio.shape[1] == 2 else np.repeat(audio, 2, axis=1)


def closeness(reference, estimate):
    """Scale-invariant signal-to-distortion ratio."""
    count = min(len(reference), len(estimate))
    a, b = reference[:count].ravel().astype("f8"), estimate[:count].ravel().astype("f8")
    target = a * (a @ b) / (a @ a)
    return float(10 * np.log10((target @ target) / max(1e-12, ((b - target) @ (b - target)))))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("songs", nargs="+")
    for name in ("--tool", "--library", "--models", "--work"):
        parser.add_argument(name, type=Path, required=True)
    parser.add_argument("--no-demucs", action="store_true")
    parser.add_argument("--output", type=Path)
    options, rows = parser.parse_args(), []
    mdx = "UVR-MDX-NET-Inst_HQ_3.onnx"
    for number, entry in enumerate(options.songs):
        song, _, stem = entry.partition("=")
        work = options.work / f"{number}-{Path(song).stem[:40]}"
        work.mkdir(parents=True, exist_ok=True)
        # At full scale, where the reference's level handling is right.
        source = work / "song.wav"
        if not source.exists():
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", song, "-ar", "44100", "-ac", "2", "-c:a", "pcm_f32le", work / "raw.wav"], check=True)
            audio = read(work / "raw.wav")
            soundfile.write(source, audio / np.abs(audio).max(), 44100, subtype="PCM_24")
        row = {"song": Path(song).name, "seconds": round(soundfile.info(source).duration, 1), "took": {}}

        def timed(name, output, command):
            if not output.exists():
                started = time.monotonic()
                done = subprocess.run([str(part) for part in command], capture_output=True, text=True)
                if done.returncode or not output.exists():
                    sys.exit(f"{name} failed on {song}: {(done.stderr or done.stdout)[-1500:]}")
                row["took"][name] = round(time.monotonic() - started, 1)
            return read(output)

        native = timed("native", work / "native.wav", [options.tool, "separate", "--model", options.models / mdx, "--library", options.library,
                                                      "--vocals", work / "native.wav", "--accompaniment", work / "native-other.wav", source])
        python = timed("python", work / "python.wav", [sys.executable, "-c", REFERENCE, source, options.models, work, mdx, "python", 0.9])
        row["nativeAgainstPython"] = round(closeness(python, native), 1)
        row["partsAddUp"] = round(float(np.abs(native + read(work / "native-other.wav") - read(source)).max()), 5)
        voices = {"native": native, "python": python}
        if not options.no_demucs:
            voices["demucs"] = timed("demucs", work / "demucs.wav", [sys.executable, "-c", REFERENCE, source, options.models, work, "htdemucs.yaml", "demucs", 0.9])
        if stem:
            if not (work / "stem.wav").exists():
                subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", stem, "-ar", "44100", "-ac", "2", work / "stem.wav"], check=True)
            real = read(work / "stem.wav")
            row["toRealStem"] = {name: round(closeness(real, voice), 1) for name, voice in {**voices, "mix": read(source)}.items()}
        print(json.dumps(row, ensure_ascii=False), flush=True)
        rows.append(row)
    if options.output:
        options.output.write_text(json.dumps(rows, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    main()
