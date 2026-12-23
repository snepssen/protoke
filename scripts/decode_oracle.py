"""Compare `protoke audio decode` with the FFmpeg conversions it replaces.

    python scripts/decode_oracle.py --tool PROTOKE --out RESULT.json AUDIO...
"""
import argparse
import concurrent.futures
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

import numpy as np

CASES = {
    "speech 16 kHz": (16000, "f32", ["-ac", "1", "-ar", "16000", "-f", "f32le"]),
    "stems 24 kHz": (24000, "f32", ["-map", "0:a:0", "-ac", "1", "-ar", "24000", "-f", "f32le"]),
    "tempo 400 Hz": (400, "f32", ["-ac", "1", "-ar", "400", "-f", "f32le"]),
    "party 2.4 kHz": (2400, "f32", ["-ac", "1", "-ar", "2400", "-f", "f32le"]),
    "waveform 16 kHz": (16000, "s16", ["-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", "-f", "s16le"]),
    "voice 4 kHz": (4000, "voice", ["-af", "highpass=f=180,lowpass=f=3400", "-ac", "1", "-ar", "4000", "-f", "f32le"]),
}


def compare(tool, path, name):
    rate, kind, options = CASES[name]
    dtype = "<i2" if kind == "s16" else "<f4"
    with tempfile.TemporaryDirectory() as folder:
        ours, theirs = Path(folder) / "a", Path(folder) / "b"
        start = time.perf_counter()
        subprocess.run(["ffmpeg", "-v", "error", "-i", path, *options, str(theirs)], check=True)
        middle = time.perf_counter()
        done = subprocess.run([tool, "audio", "decode", "--rate", str(rate), "--format", kind, path, str(ours)],
                              capture_output=True, text=True)
        end = time.perf_counter()
        if done.returncode:
            return {"file": Path(path).name, "case": name, "refused": json.loads(done.stdout)["error"]}
        a, b = np.fromfile(ours, dtype), np.fromfile(theirs, dtype)
    n = min(len(a), len(b))
    gap = np.abs(a[:n].astype(float) - b[:n]) / (32768 if kind == "s16" else 1)
    return {"file": Path(path).name, "case": name, "identical": len(a) == len(b) and np.array_equal(a, b),
            "samples": [len(a), len(b)], "different": int((gap > 0).sum()), "largest": float(gap.max()) if n else None,
            "loudest": float(np.abs(b).max()) / (32768 if kind == "s16" else 1),
            "where": int(gap.argmax()) if n else None, "seconds": [round(end - middle, 2), round(middle - start, 2)]}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tool", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("audio", nargs="+")
    options = parser.parse_args()
    with concurrent.futures.ThreadPoolExecutor(max(1, (os.cpu_count() or 4) // 2)) as pool:
        rows = list(pool.map(lambda job: compare(options.tool, *job), [(p, c) for p in options.audio for c in CASES]))
    Path(options.out).write_text(json.dumps(rows, indent=1) + "\n", encoding="utf-8")
    for row in rows:
        print(f"{row['file'][:26]:26} {row['case']:16}", row.get("refused") or
              ("identical" if row["identical"] else f"{row['different']} differ, largest {row['largest']:.2e} at {row['where']}"),
              row.get("samples", ""), row.get("seconds", ""))


if __name__ == "__main__":
    main()
