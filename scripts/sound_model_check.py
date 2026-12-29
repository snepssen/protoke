"""The optional sound timing model in the packaged Mac app, from not installed to installed, damaged, repaired and removed.

    python scripts/sound_model_check.py Protoke.app --package FOLDER --song AUDIO --work FOLDER [--output REPORT.json]

FOLDER holds the five files of the release `sound-timing-1.0.0`. A server on this computer hands them out, spoiled ones
too; the repair downloads the published model from GitHub. Uses the sandbox and the session of native_only_check.py: a home
folder of its own, and Python cannot run unseen.
"""
import argparse
from functools import partial
import http.server
import json
import os
from pathlib import Path
import shutil
import sys
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from native_only_check import Check, Session  # noqa: E402

NAME, LOOK = "soundTiming", dict(face=False, compositionMode="artwork", separateVocals=True)


class Handler(http.server.SimpleHTTPRequestHandler):
    spoil, asked = False, []

    def copyfile(self, source, out):
        data = source.read()
        Handler.asked.append(self.path)
        out.write(bytes([data[0] ^ 1]) + data[1:] if Handler.spoil else data)

    def log_message(self, *_):
        pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    for name in ("--package", "--song", "--work"):
        parser.add_argument(name, type=Path, required=True)
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    shutil.rmtree(options.work, ignore_errors=True)
    options.work.mkdir(parents=True)
    os.environ.pop("PROTOKE_WORD_SOUNDS_DIR", None)
    check = Check(options.app, options.work, None)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(options.package)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    source, sessions = f"http://127.0.0.1:{server.server_port}", []

    def session(models=True, **extra):
        for old in sessions:
            if old.process.poll() is None:
                old.close()
        check.environment = {k: v for k, v in check.environment.items() if k != "PROTOKE_WORD_SOUNDS_SOURCE"} | extra
        made = Session(check, models=models, offline=False)                            # offline would also forbid this download
        sessions.append(made)
        return made

    def state(s):
        return s.ask("studio/component-status", {}).get(NAME)

    def act(s, action):
        s.ask(f"studio/component-{action}", {"component": NAME, "confirmed": True})
        while (row := state(s))["running"]:
            time.sleep(.05)
        return row

    def switch(s):
        d = s.ask("defaults")
        return d.get("wordSoundsAvailable"), d.get("wordSoundsNeeds")

    staged = {"PROTOKE_WORD_SOUNDS_SOURCE": source}
    s = session()
    missing = (False, "Its model is not installed. Set it up in Settings.")
    row = state(s)
    check.note("offered, not installed", row and not row["ready"] and not row["model"] and switch(s) == missing, str(switch(s)))
    song = options.work / "song"
    shutil.copytree(options.song.parent, song)
    track, _ = s.open(song / options.song.name, **LOOK, experimentalWordSounds=True)
    check.note("asked for without its model, a song prepares as usual and says why", all(len(w.get("karaokeUnits") or []) <= 1 for w in track["words"]) and s.stages.get("sounds") == "model-absent", f"{len(track['words'])} words, stages {s.stages}")
    ordinary = [(w["text"], w["start"], w["end"]) for w in track["words"]]

    s = session(**staged)
    Handler.spoil = True
    row = act(s, "setup")
    check.note("wrong bytes are refused with a reason", not row["model"] and "checksum" in (row["error"] or ""), row["error"])
    Handler.spoil = False
    started = time.monotonic()
    row = act(s, "setup")
    folder = Path(row["modelFolder"])
    files = sorted(p.name for p in folder.iterdir())
    check.note("installed, with its credits", row["ready"] and not row["error"] and "NOTICE.txt" in files and str(folder).startswith(str(check.home.resolve())) or str(folder).startswith(str(check.home)), f"{time.monotonic() - started:.2f} s, {files}, {row['removable']} bytes")
    check.note("the switch works at once", switch(s) == (True, None), str(switch(s)))
    before = len(Handler.asked)
    act(s, "setup")
    check.note("a second set-up downloads nothing", len(Handler.asked) == before)

    server.shutdown()
    s = session()                                                                      # no address, no server
    row = act(s, "check")
    check.note("works offline after that", row["ready"] and "matches its checksum" in (row["note"] or ""), row["note"])
    for old in song.glob("*"):
        if old.name not in {p.name for p in options.song.parent.iterdir()}:
            shutil.rmtree(old) if old.is_dir() else old.unlink()
    track, seconds = s.open(song / options.song.name, **LOOK, experimentalWordSounds=True)
    divided = sum(len(w.get("karaokeUnits") or []) > 1 for w in track["words"])
    check.note("a song gets sound timing, word edges unchanged", s.stages.get("sounds") == "succeeded" and divided and ordinary == [(w["text"], w["start"], w["end"]) for w in track["words"]], f"{seconds:.1f} s, {divided} of {len(track['words'])} divided")
    s.studio("project-save", destination=str(options.work / "saved"))
    words = s.ask(f"studio/{s.job}/0/track")["words"]

    s = session(models=False)
    needs = switch(s)
    check.note("without the phoneme model it says what is missing", needs[0] is False and "Acoustic recognition" in (needs[1] or "") and state(s)["model"], str(needs))

    file = folder / "word-sounds.json"
    good = file.read_bytes()
    file.write_bytes(good[:-1] + b" ")
    s = session()
    row = act(s, "check")
    check.note("a damaged file is found", "damaged" in (row["error"] or "") and not row["ready"] and switch(s) == (False, "Its model is damaged. Set it up again in Settings."), f"{row['error']} / {switch(s)}")
    row = act(s, "setup")
    check.note("repaired from the published release", row["ready"] and not row["error"] and file.read_bytes() == good and switch(s) == (True, None), row["error"] or "")
    row = s.ask("studio/component-remove", {"component": NAME, "confirmed": True})
    check.note("removed, nothing left behind", not folder.exists() and not folder.parent.exists() and row["removable"] == 0)
    check.note("offered again after that", not state(s)["model"] and switch(s) == missing, str(switch(s)))
    again, _ = s.open(options.work / "saved/Protoke.project.json")
    check.note("a saved project keeps its highlighting without the model", again["words"] == words)
    s.close()
    python = [line for x in sessions for line in x.seen if "python" in line.lower() or "app.py" in line]
    check.note("no Python process", not python and not check.calls.exists(), str(python[:2]) if python else "")
    inside = [p.name for p in options.app.rglob("*") if "wordsounds" in p.name.lower() or p.name == "word-sounds.json"]
    check.note("the app does not carry the model", not inside, str(inside))
    if options.output:
        options.output.write_text(json.dumps(check.rows, indent=1, ensure_ascii=False) + "\n")
    return 1 if check.failures else 0


if __name__ == "__main__":
    sys.exit(main())
