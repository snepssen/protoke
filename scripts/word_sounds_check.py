"""Experimental sound timing in the packaged Mac app: with the switch off nothing changes, with it on only highlighting does.

    python scripts/word_sounds_check.py Protoke.app --song AUDIO --work FOLDER [--before OLD.app] [--output REPORT.json]

The model is not part of the app: name its folder in PROTOKE_WORD_SOUNDS_DIR (research/e50/package50.py makes it).
Uses the sandbox and the session of native_only_check.py, so Python cannot run unseen. With --before, the same song is
prepared by an app without this feature and both prepared documents must be the same.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from native_only_check import Check, Session, whole  # noqa: E402

LOOK = dict(face=False, compositionMode="artwork", separateVocals=True)


def prepared(app, song, work, name, **request):
    """One preparation in a home folder of its own, saved as a project before anything is changed, and its document."""
    place = work / name
    place.mkdir(parents=True)
    check = Check(app, place, None)
    folder = place / "song"
    shutil.copytree(song.parent, folder)
    session = Session(check, models=True)
    track, seconds = session.open(folder / song.name, **LOOK, **request)
    session.studio("project-save", destination=str(place / "as-prepared"))
    document = place / "as-prepared/Prepared/Song.json"
    return check, session, track, seconds, document, json.loads(document.read_text())


def resumed(app, work, name):
    """An earlier preparation of this script, opened again."""
    place = work / name
    for old in ("home", "tmp", "bin"):
        shutil.rmtree(place / old, ignore_errors=True)
    check, started = Check(app, place, None), time.monotonic()
    session = Session(check, models=True)
    track, _ = session.open(place / "as-prepared/Protoke.project.json")
    document = place / "as-prepared/Prepared/Song.json"
    return check, session, track, time.monotonic() - started, document, json.loads(document.read_text())


def plain(document, place):
    """What two preparations of one song must share: everything except places, the colour drawn by lot, stopwatch readings and checksums of moved files."""
    text = json.dumps(document, sort_keys=True).replace(str(place.resolve()), "").replace(str(place), "")
    value = json.loads(text)
    value["song"].pop("colourSeed")
    value.pop("files", None)

    def clean(v):
        if isinstance(v, dict):
            return {k: clean(x) for k, x in v.items() if k not in ("key", "inputSignature", "cost")}
        if isinstance(v, list):
            return [clean(x) for x in v]
        return "<path>" if isinstance(v, str) and "/" in v and len(v) > 24 else v
    return clean(value)


def differences(a, b, where=""):
    if isinstance(a, dict) and isinstance(b, dict):
        return [d for k in sorted({*a, *b}) for d in ([f"{where}.{k} only in one"] if (k in a) != (k in b) else differences(a[k], b[k], f"{where}.{k}"))]
    if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        return [d for i, (x, y) in enumerate(zip(a, b)) for d in differences(x, y, f"{where}[{i}]")]
    return [] if a == b else [where]


def edges(words):
    return [(w["text"], w["start"], w["end"]) for w in words]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--song", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--before", type=Path)
    parser.add_argument("--project", type=Path, help="a project an earlier version saved with sound timing (needs --before)")
    parser.add_argument("--resume", action="store_true", help="use the preparations of the last run in --work")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    if options.work.exists() and not options.resume:
        shutil.rmtree(options.work)
    shutil.rmtree(options.work / "saved", ignore_errors=True)
    jobs = [(options.app, "on", dict(experimentalWordSounds=True)), (options.app, "off", {})] + ([(options.before, "before", {})] if options.before else [])
    with ThreadPoolExecutor(2) as pool:
        on, off, *before = pool.map(lambda j: resumed(j[0], options.work, j[1]) if options.resume else prepared(j[0], options.song, options.work, j[1], **j[2]), jobs)
    check, session, track, seconds, _, document = on
    words, stage = track["words"], next((s for s in document["stages"] if s["stage"] == "sounds"), {})
    divided = [w for w in words if len(w.get("karaokeUnits") or []) > 1]
    check.note("prepared with sound timing", stage.get("status") == "succeeded" and bool(divided),
               f"{seconds:.1f} s against {off[3]:.1f} s without, {len(words)} words, {len(divided)} divided, {stage}")
    check.note("off leaves no trace", not any(s["stage"] == "sounds" for s in off[5]["stages"]) and "sounds" not in off[5]["acoustic"])
    if before:
        found = differences(plain(before[0][5], options.work / "before"), plain(off[5], options.work / "off"))
        check.note("off is what the earlier app prepares", not found, str(found[:8]) if found else f"{len(json.dumps(off[5]))} characters compared")
    check.note("word edges and text are the same with it on", edges(words) == edges(off[2]["words"]))
    joined = all("".join(u["active"] for u in w["karaokeUnits"]) == w["text"] and abs(w["karaokeUnits"][0]["start"] - w["start"]) < .0051 and abs(w["karaokeUnits"][-1]["end"] - w["end"]) < .0051
                 and all(a["end"] == b["start"] for a, b in zip(w["karaokeUnits"], w["karaokeUnits"][1:])) for w in divided)
    check.note("divided words join exactly", joined)
    modes = {}
    for mode in ("word", "syllable", "sound", "adaptive"):
        session.studio("pilot-presentation", mode=mode)
        shown = session.ask(f"studio/{session.job}/0/track")["words"]
        modes[mode] = sum(len(w.get("karaokeUnits") or []) > 1 for w in shown)
        if edges(shown) != edges(words):
            check.note(f"{mode} keeps the word edges", False)
    check.note("each highlighting level works", modes["word"] == 0 and modes["syllable"] <= modes["sound"] and 0 < modes["adaptive"] <= modes["sound"], str(modes))
    for position in (divided[0]["start"], divided[0]["karaokeUnits"][1]["start"] + .01, divided[-1]["end"]):
        started = time.monotonic()
        session.studio("gpu-preview", position=position)
    check.note("seeks and previews", True, f"last {1000 * (time.monotonic() - started):.0f} ms")
    index = words.index(divided[0])
    focus = session.studio("word-focus", word=index)["focus"]
    a, b = focus["low"], focus["high"]
    session.studio("word", word=index, start=round(a + .3 * (b - a), 3), end=round(a + .7 * (b - a), 3), revisit=True)
    corrected = session.ask(f"studio/{session.job}/0/track")["words"][index]
    check.note("a corrected word is the person's again", len(corrected.get("karaokeUnits") or []) <= 1 and corrected.get("manual") is True, str((corrected["start"], corrected["end"])))
    saved = options.work / "saved"
    session.studio("project-save", destination=str(saved))
    kept = session.ask(f"studio/{session.job}/0/track")["words"]
    session.close()
    check.note("the record travels with the project", any(p.name.startswith("word-sounds") for p in saved.rglob("*.json")))
    again = Session(check)                                                            # without any model
    after, seconds = again.open(saved / "Protoke.project.json")
    check.note("opened again without models, highlighting kept", after["words"] == kept, f"{seconds:.2f} s, {sum(len(w.get('karaokeUnits') or []) > 1 for w in after['words'])} divided")
    started = time.monotonic()
    again.studio("render", outputs={"0": "keep"}, renderer="gpu")
    state = again.finish(again.job)
    result = (state["results"] or ["none"])[0]
    video = Path(result["path"] if isinstance(result, dict) else result)
    check.note("exported", state["status"] == "done" and video.is_file(), f"{time.monotonic() - started:.1f} s, {state['errors'] or video.name}")
    if video.is_file():
        check.note("every frame in time", *whole(video))
    again.close()
    for other in (off, *before):
        other[1].close()
    if options.project and options.before:
        seen = []
        for name, app in (("old-app", options.before), ("new-app", options.app)):
            place = options.work / name
            shutil.rmtree(place, ignore_errors=True)
            shutil.copytree(options.project, place / "project")
            session = Session(Check(app, place, None))
            session.open(place / "project/Protoke.project.json")
            answers = {}
            for mode in ("word", "syllable", "sound", "adaptive"):
                session.studio("pilot-presentation", mode=mode)
                answers[mode] = session.ask(f"studio/{session.job}/0/track")["words"]
            session.close()
            seen.append(answers)
        check.note("a project saved by an earlier version is shown as before", seen[0] == seen[1],
                   str({m: sum(len(w.get("karaokeUnits") or []) > 1 for w in v) for m, v in seen[1].items()}))
    python = [line for s in (session, again, off[1]) for line in s.seen if "python" in line.lower() or "app.py" in line]
    check.note("no Python process", not python and not check.calls.exists(), str(python[:2]) if python else "")
    if options.output:
        options.output.write_text(json.dumps(check.rows, indent=1, ensure_ascii=False) + "\n")
    return 1 if check.failures else 0


if __name__ == "__main__":
    sys.exit(main())
