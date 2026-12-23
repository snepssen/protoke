"""Show that a prepared song's document loses nothing.

Prepares songs with the app's own preparation, writes each as a document, reads it back and
compares every value, its type and what the studio answers from it. Then it saves the song as a
project with Python and with the native tool, whose files must be the same bytes, moves the
project, opens it again without the recognisers and compares once more. Songs and projects are
copied first and all caches are private, so nothing of the person's changes.

    python scripts/prepared_song_oracle.py --app Protoke.app --work EMPTY_FOLDER SONG_OR_PROJECT...
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
SETTINGS = {"plain": {}, "director": {"director": True, "directorSeed": 77, "face": True, "compositionMode": "hybrid"},
            "pilot": {"_acousticPilot": True}}


def differences(a, b, where="", found=None):
    """Every place where two values differ in content or type."""
    import numpy as np
    found = [] if found is None else found
    if len(found) > 20:
        return found
    a = float(a) if isinstance(a, np.float64) else a      # a float in every use the studio makes of it
    if type(a) is not type(b):
        found.append(f"{where}: {type(a).__name__} became {type(b).__name__}")
    elif isinstance(a, dict):
        if list(a) != list(b):
            found.append(f"{where}: fields {[k for k in a if k not in b]} lost, {[k for k in b if k not in a]} new, or reordered")
        for key in a:
            if key in b:
                differences(a[key], b[key], f"{where}.{key}", found)
    elif isinstance(a, (list, tuple)):
        if len(a) != len(b):
            found.append(f"{where}: {len(a)} entries became {len(b)}")
        for index, (x, y) in enumerate(zip(a, b)):
            differences(x, y, f"{where}[{index}]", found)
    elif isinstance(a, np.ndarray):
        if a.dtype != b.dtype or a.shape != b.shape or a.tobytes() != b.tobytes():
            found.append(f"{where}: measurements differ")
    elif isinstance(a, float):
        if a.hex() != b.hex():
            found.append(f"{where}: {a!r} became {b!r}")
    elif hasattr(a, "__dict__"):
        differences(vars(a), vars(b), where, found)
    elif a != b:
        found.append(f"{where}: {a!r} became {b!r}"[:200])
    return found


def without(prepared):
    """What a document keeps: the running studio's own caches are left out."""
    kept = {k: v for k, v in prepared.items() if not k.startswith("_") or k in (
        "_projectStems", "_projectDirection", "_directionSnapshot", "_directorArtwork")}
    if kept.get("evidence"):
        kept["evidence"] = {**kept["evidence"], "stats": [], "cache": str(kept["evidence"]["cache"])}
    return dict(sorted((k, v) for k, v in kept.items() if v is not None))


def tree(folder):
    return {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(folder.rglob("*")) if p.is_file()}


def saved_and_opened(app, prepared, folder, row):
    """What changes when the song is saved as a project, moved and opened again."""
    import native_project
    import portable_project
    import prepared_song
    found = []
    settings = {k: v for k, v in prepared["settings"].items() if k in app.DEFAULTS or k in app.SETTING_KEYS}
    document = prepared_song.write(prepared, prepared["folder"])
    stems = portable_project.stems_of(prepared, Path(prepared["audio"]), app.FFPROBE)
    options = dict(packed=True, include_evidence=False, document=document)
    python, native = folder / "python", folder / "native"
    started = time.perf_counter()
    portable_project.create_here(python, prepared, settings, stems, **options)
    row["saveSeconds"] = {"python": round(time.perf_counter() - started, 3)}
    started = time.perf_counter()
    if not native_project.create(native, prepared, settings, stems, direction=prepared.get("_directionSnapshot"), **options):
        return ["the native tool did not save it"]
    row["saveSeconds"]["native"] = round(time.perf_counter() - started, 3)
    one, two = tree(python), tree(native)
    found += [f"{name} is not the same from both writers" for name in sorted({**one, **two}) if one.get(name) != two.get(name)]
    text = (native / prepared_song.FOLDER / prepared_song.DOCUMENT).read_text()
    found += [f"a private path: {text[m.start() - 40:m.end() + 60]}" for m in re.finditer(r"/(Users|Volumes|private|opt)/", text)][:3]
    moved = folder / "elsewhere" / "Moved – ż"
    moved.parent.mkdir()
    shutil.move(native, moved)
    shutil.rmtree(python)
    before = tree(moved)
    models = {name: os.environ.pop(name) for name in ("PROTOKE_PHONETIC_CLI", "PROTOKE_E23_CLI", "HF_HUB_CACHE")}
    try:
        item, = app.studio_inputs({"tracks": [{"project": str(moved / portable_project.MANIFEST)}], "recognise": not settings["lyricFree"]})
        work = folder / "job2"
        work.mkdir()
        log = {"log": []}
        started = time.perf_counter()
        again = app.reopened(log, item, app.studio_settings({}), str(work))
        row["openSeconds"] = round(time.perf_counter() - started, 3)
    finally:
        os.environ.update(models)
    if again is None:
        return found + ["it was not opened as saved: " + " ".join(map(str, log["log"]))]
    if tree(moved) != before:
        found.append("opening it changed its files")
    # The same song, but for where its files are now.
    def shown(p):
        answer = app.studio_track(p)
        summary = answer.pop("summary", {})
        for key in ("rawTranscript", "vocalSource"):       # where the file is: what matters is which
            if answer.get(key):
                answer[key] = hashlib.sha256(Path(answer[key]).read_bytes()).hexdigest()
        answer.pop("analysisReport", None)                 # a project leaves it out unless asked to include evidence
        return json.dumps(answer, sort_keys=True, default=str), {k: v for k, v in summary.items() if k not in ("name", "output", "audio")}
    (track, summary), (other, moved_summary) = shown(prepared), shown(again)
    if track != other:
        a, b = json.loads(track), json.loads(other)
        found += [f"track.{k}" for k in {**a, **b} if a.get(k) != b.get(k)]
    row["summaryChanges"] = sorted(k for k in {**summary, **moved_summary} if summary.get(k) != moved_summary.get(k))
    for key in ("duration", "colour_seed", "reference", "analysis", "structure", "vocalWave", "acousticPilot", "pilotProjection",
                "stages", "generatedTimeline", "timingSource", "_directionSnapshot"):
        differences(prepared.get(key), again.get(key), key, found)
    for key in ("evidence", "shared"):
        a, b = prepared.get(key), again.get(key)
        if a and key == "evidence":
            a, b = [{k: {n: v for n, v in s.items() if n not in ("path", "sourcePath")} for k, s in e["sources"].items()} for e in (a, b)]
        differences(a, b, key, found)
    if direction := prepared.get("_directionSnapshot"):
        app.direction_for(log, again, again["settings"])
        if again["_directionSnapshot"] != direction:
            found.append("the scenes were planned again")
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("songs", nargs="+", type=Path)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--settings", nargs="+", choices=SETTINGS, default=list(SETTINGS))
    parser.add_argument("--home", type=Path, help="a private home folder to keep between runs, for its caches")
    parser.add_argument("--tool", type=Path, help="another `protoke` than the app's")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    args.work = args.work.resolve()
    args.work.mkdir(parents=True, exist_ok=True)
    if any(args.work.iterdir()):
        raise SystemExit("The work folder must be empty.")
    sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
    import packaged_health
    home = (args.home or args.work / "home").resolve()
    home.mkdir(parents=True, exist_ok=True)
    tools = args.app.resolve() / "Contents/MacOS"
    import acoustic_performance
    import ipa_model
    os.environ.update(
        HF_HUB_CACHE=str(packaged_health.HOME / ".cache/huggingface/hub"), HF_HUB_OFFLINE="1",
        PROTOKE_MUSIC_MODEL_DIR=str(acoustic_performance.managed_root()), PROTOKE_IPA_MODEL_DIR=str(ipa_model.managed_root()),
        PROTOKE_E24_MODELS=str(packaged_health.PILOT.parent), PROTOKE_E23_CLI=str(tools / "protokepilot"),
        PROTOKE_PHONETIC_CLI=str(tools / "protokealign"), PROTOKE_RENDER_CLI=str(tools / "protokerender"),
        PROTOKE_DIRECTOR_CLI=str(args.tool.resolve() if args.tool else tools / "protoke"), HOME=str(home))
    import app
    import prepared_song
    rows = []
    for number, source in enumerate(args.songs):
        for name in args.settings:
            folder = args.work / f"{number}-{name}"
            song = folder / "song"
            shutil.copytree(source.parent, song)
            job_folder = folder / "job"
            job_folder.mkdir()
            entry = {"project": str(song / source.name)} if source.name == app.portable_project.MANIFEST else {
                **app.studio_assets(str(song / source.name)), "audio": str(song / source.name)}
            row = {"song": source.parent.name, "settings": name}
            rows.append(row)
            try:
                item, = app.studio_inputs({"tracks": [entry], "recognise": True})
                settings = app.studio_settings({**SETTINGS[name], "separateVocals": False, "format": "landscape"})
                settings["_acousticPilot"] = name == "pilot"
                if item.get("_projectSettings") and name == "director":
                    item["_projectSettings"] = {**item["_projectSettings"], **SETTINGS[name]}
                prepared = app.prepare_studio_track({"log": []}, item, settings, str(job_folder))
            except Exception as error:
                row["error"] = f"{type(error).__name__}: {error}"
                print(json.dumps(row), flush=True)
                continue
            started = time.perf_counter()
            path = prepared_song.write(prepared, job_folder)
            row["writeSeconds"] = round(time.perf_counter() - started, 3)
            started = time.perf_counter()
            again = prepared_song.read(path)
            row["readSeconds"] = round(time.perf_counter() - started, 3)
            row["bytes"] = {file: (job_folder / file).stat().st_size for file in (prepared_song.DOCUMENT, prepared_song.ARRAYS)}
            row["words"] = len(prepared["draft"].words) if prepared["draft"] else 0
            row["parts"] = sorted(k for k, v in without(prepared).items() if v is not None)
            found = differences(without(prepared), without(again))
            shown = [json.dumps(app.studio_track(p), sort_keys=True, default=str) for p in (prepared, again)]
            if shown[0] != shown[1]:
                found.append("the studio's answer for the song differs")
            found += [f"project: {line}" for line in saved_and_opened(app, prepared, folder, row)]
            row["different"] = found
            print(json.dumps({k: v for k, v in row.items() if k != "parts"}), flush=True)
    summary = {"schema": "protoke.prepared-song-oracle/1", "rows": rows,
               "failed": sum(bool(r.get("different") or r.get("error")) for r in rows)}
    if args.output:
        args.output.write_text(json.dumps(summary, indent=1))
    print(f"{len(rows)} prepared songs, {summary['failed']} different or failed")
    return bool(summary["failed"])


if __name__ == "__main__":
    raise SystemExit(main())
