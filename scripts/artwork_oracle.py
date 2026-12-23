"""Compare the native artwork analysis with Python's: the report and every picture made from it.

    python scripts/artwork_oracle.py --tool PROTOKE --work FOLDER [--finder PROTOKEALIGN] PICTURE...

Reports must be equal. Pictures may differ by one step of 255 where cosines round differently; the
largest step and the number of differing samples are shown. Without --finder contrast decides.
"""
import argparse
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import time
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
import numpy as np  # noqa: E402
import app  # noqa: E402
import artwork  # noqa: E402
from music_oracle import difference  # noqa: E402


def samples(path):
    """An RGBA picture without row filters, which is what both sides write."""
    data, at, body = Path(path).read_bytes(), 8, b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        chunk = data[at + 8:at + 8 + size]
        assert zlib.crc32(kind + chunk) == struct.unpack(">I", data[at + 8 + size:at + 12 + size])[0], path
        if kind == b"IHDR":
            w, h = struct.unpack(">II", chunk[:8])
        body += chunk if kind == b"IDAT" else b""
        at += 12 + size
    rows = np.frombuffer(zlib.decompress(body), np.uint8).reshape(h, 1 + 4 * w)
    assert not rows[:, 0].any(), path
    return rows[:, 1:].astype(int)


def main():
    options = argparse.ArgumentParser()
    options.add_argument("--tool", required=True)
    options.add_argument("--work", required=True)
    options.add_argument("--finder")
    options.add_argument("pictures", nargs="+")
    options = options.parse_args()
    work = Path(options.work)
    shutil.rmtree(work, ignore_errors=True)
    failed = largest = 0
    for number, picture in enumerate(options.pictures):
        folders = [work / f"{number}-{side}" for side in ("python", "native")]
        for folder in folders:
            folder.mkdir(parents=True)
        started = time.time()
        try:
            mine = json.loads(json.dumps(artwork.analyse(picture, folders[0], app.FFMPEG, app.FFPROBE, options.finder)))
        except (OSError, ValueError, KeyError, IndexError, subprocess.SubprocessError) as error:
            mine = {"error": str(error)}
        seconds = time.time() - started
        request = work / f"{number}.json"
        request.write_text(json.dumps([{k: v for k, v in {"do": "artwork", "path": str(picture), "cache": str(folders[1]), "finder": options.finder}.items() if v}]))
        answer = json.loads(subprocess.run([options.tool, "song", str(request)], capture_output=True, text=True, check=True).stdout)
        name = Path(picture).name
        if "error" in answer or "error" in mine:
            same = "error" in answer and "error" in mine
            failed += not same
            print(f"{name}: {'refused by both' if same else 'ONLY ONE FAILED'}: {mine.get('error')!r:.90} | {answer.get('error')!r:.90}")
            continue
        theirs, notes = answer["answer"]["analysis"], []

        def assets(result):
            return [result["protection"][k] for k in ("plate", "overlay", "safeMotion")] + [result.get("subject"), result.get("background"), *result.get("rim", [])]

        def named(value, root):
            if isinstance(value, dict):
                return {k: named(v, root) for k, v in value.items()}
            if isinstance(value, list):
                return [named(v, root) for v in value]
            return Path(value).name if isinstance(value, str) and value.startswith(str(root)) else value
        wrong = difference(named(mine, folders[0]), named(theirs, folders[1]))
        for a, b in zip(assets(mine), assets(theirs)):
            if a and b and a != b:
                gap = np.abs(samples(a) - samples(b))
                largest = max(largest, int(gap.max()))
                if gap.any():
                    notes.append(f"{Path(a).name} {np.count_nonzero(gap)} samples by up to {gap.max()}")
        bad = wrong or any(int(n.rsplit(" ", 1)[1]) > 1 for n in notes)
        failed += bool(bad)
        print(f"{name}: {mine['source']['width']}x{mine['source']['height']}, {mine['method']}, Python {seconds:.1f} s, native {answer['answer']['seconds']:.1f} s; "
              f"report {wrong or 'equal'}; pictures {'; '.join(notes) or 'equal'}", flush=True)
    print("different:", failed, "largest step:", largest)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
