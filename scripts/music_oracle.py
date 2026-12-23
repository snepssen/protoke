"""Compare the native musical measurements and structure with Python's, on real songs.

    python scripts/music_oracle.py --tool PROTOKE --work FOLDER [--quality detailed] [--timeline FILE] SONG...

SONG is an audio file, with its stems beside it where it has any, or `A+role=B`: the song A with B
as its stem of that role. Two comparisons, so that a difference can be placed:

  structure     both sides start from Python's measurements and samples; documents must be equal
  measurements  each side decodes and measures for itself

NumPy transforms in single precision and the app in double, so measurements agree to rounding. What
is reported for them is the largest and the usual difference of each field, relative to its range,
the events that differ, and the structure that follows from each side's own measurements.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import numpy as np  # noqa: E402
import app  # noqa: E402
import music_structure  # noqa: E402
import stem_evidence  # noqa: E402


def difference(a, b, where=""):
    """The first place where two JSON values differ."""
    if type(a) is not type(b):
        return f"{where}: {a!r:.60} | {b!r:.60}"
    if isinstance(a, dict):
        if list(a) != list(b):
            return f"{where}: fields {list(a)} | {list(b)}"
        return next((d for k in a if (d := difference(a[k], b[k], f"{where}.{k}"))), None)
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{where}: {len(a)} | {len(b)} items"
        return next((d for i in range(len(a)) if (d := difference(a[i], b[i], f"{where}[{i}]"))), None)
    return None if a == b else f"{where}: {a!r:.60} | {b!r:.60}"


def structural(a, b):
    """How two structures differ in what a viewer sees."""
    def beats(s):
        return [e["time"] for e in s["events"] if e["kind"] == "beat"]
    mine, theirs = beats(a), beats(b)
    near = sum(any(abs(x - y) <= .021 for y in mine) for x in theirs) / max(1, len(theirs))
    sections = [[(r["start"], r["label"], sorted(r["tags"])) for r in s["sections"]] for s in (a, b)]
    channels = {k: float(np.abs(np.subtract(a["channels"][k], b["channels"][k])).max()) for k in a["channels"] if a["channels"][k]}
    worst = max(channels, key=channels.get)
    return (f"tempo {a['tempo']['bpm']} | {b['tempo']['bpm']}, beats {len(theirs)} | {len(mine)} ({near:.2%} shared), "
            f"sections {'equal' if sections[0] == sections[1] else sections}, largest curve difference {channels[worst]:.3f} ({worst})")


def main():
    options = argparse.ArgumentParser()
    options.add_argument("--tool", required=True)
    options.add_argument("--work", required=True)
    options.add_argument("--quality", default="standard")
    options.add_argument("--timeline")
    options.add_argument("songs", nargs="+")
    options = options.parse_args()
    work = Path(options.work)
    failed = 0
    for number, name in enumerate(options.songs):
        song, *extra = name.split("+")
        song = Path(song)
        folder = work / f"{number}-{options.quality}"
        folder.mkdir(parents=True, exist_ok=True)
        tracks, warnings = stem_evidence.sources(song, "automatic", app.FFPROBE, declared_sources=[
            {"id": role, "role": role, "path": path, "sha256": stem_evidence.identity(path), "origin": "classified"}
            for role, path in (entry.split("=", 1) for entry in extra)] if extra else None)
        started = time.time()
        evidence = stem_evidence.analyse(tracks, work / "cache", app.FFMPEG, options.quality)
        pcm = np.memmap(stem_evidence.decoded(tracks[0], work / "cache", app.FFMPEG)[0], dtype="<f4", mode="r")
        timeline = json.loads(Path(options.timeline).read_text()) if options.timeline else None
        structure = json.loads(json.dumps(music_structure.build(evidence, timeline, pcm)))
        seconds = time.time() - started
        rows = []
        for ident, source in evidence["sources"].items():
            for field, values in source["features"].items():
                # Only pitchMovement is a double, and the structure does not use it.
                assert values.dtype == np.float32 or field == "pitchMovement", field
                (folder / f"{ident}.{field}.f32").write_bytes(values.astype("<f4").tobytes())
            rows.append({k: source[k] for k in ("id", "role", "path", "offsetUs", "durationUs", "signature")} | {"features": list(source["features"])})
        pcm.tofile(folder / "master.pcm")
        own = folder / "native"
        own.mkdir(exist_ok=True)
        questions = [{"do": "music", "folder": str(folder), "pcm": str(folder / "master.pcm"), "timeline": options.timeline,
                      "given": {"stepUs": evidence["stepUs"], "durationUs": evidence["durationUs"], "sources": rows}},
                     {"do": "music", "folder": str(own), "audio": str(song), "quality": options.quality, "timeline": options.timeline,
                      "stems": [{"id": t["id"], "role": t["role"], "path": t["path"], "sha256": t["sha256"], "origin": "classified"} for t in tracks[1:]] if extra else None}]
        request = folder / "request.json"
        request.write_text(json.dumps([{k: v for k, v in q.items() if v is not None} for q in questions]))
        lines = subprocess.run([options.tool, "song", str(request)], capture_output=True, text=True, check=True).stdout.splitlines()
        given, measured = (json.loads(line) for line in lines)
        if "error" in given or "error" in measured:
            print(song.name, "FAILED", given.get("error"), measured.get("error"))
            failed += 1
            continue
        wrong = difference(structure, given["answer"]["structure"])
        failed += wrong is not None
        print(f"{song.name}: {tracks[0]['durationUs'] / 1e6:.0f} s, {len(tracks)} sources, Python {seconds:.1f} s, native {measured['answer']['seconds']:.1f} s")
        print("  structure from the same measurements:", wrong or "equal")
        theirs = measured["answer"]["evidence"]
        wrong = difference([{k: t[k] for k in t} for t in tracks], [{k: row[k] for k in tracks[0]} for row in theirs["sources"]]) or difference(warnings, theirs["warnings"])
        failed += wrong is not None
        print("  sources:", wrong or "equal")
        for row in theirs["sources"]:
            source, notes = evidence["sources"][row["id"]], []
            for field, values in source["features"].items():
                mine = np.fromfile(own / f"{row['id']}.{field}.f32", dtype="<f4")
                if len(mine) != len(values):
                    notes.append(f"{field} has {len(mine)} of {len(values)}")
                    continue
                gap = np.abs(mine.astype(float) - values) / max(float(np.ptp(values)), 1e-9)
                if gap.max() > 1e-4:
                    notes.append(f"{field} {gap.max():.1e} (over 1e-4 in {np.mean(gap > 1e-4):.3%})")
            def kinds(events):
                return {(e["kind"], e["time"], e["duration"]) for e in events}
            a, b = kinds(source["events"]), kinds(row["events"])
            print(f"  {row['id']}: {len(a)} events, {len(a ^ b)} differ;", "; ".join(notes) or "every field within 1e-4 of its range")
        print("  structure from its own measurements:", structural(structure, measured["answer"]["structure"]))
    print("different:", failed)
    return 1 if failed else 0


if __name__ == "__main__":
    os.environ.pop("PROTOKE_DIRECTOR_CLI", None)      # FFmpeg decodes for the reference
    sys.exit(main())
