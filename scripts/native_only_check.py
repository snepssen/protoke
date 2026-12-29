"""Prove what the packaged Mac app does without Python, and that it never starts it.

    python scripts/native_only_check.py Protoke.app --work FOLDER [--config FOLDER] [--project FOLDER]... [--song AUDIO]... [--output REPORT.json]

Every program is started under a sandbox that refuses to run anything named
python, so nothing can fall back to it unseen. A stand-in, named by
PROTOKE_PYTHON, may run and writes down that it was called. The app's
descendants are also watched for Python under another name. Nothing here
touches the person's own settings: each run has a home folder of its own,
seeded with copies when --config is given.

With --project, a copy of each saved project goes through the whole creative workflow, in a home
folder without any model: open, preview, change the lyrics, the face, the highlighting and one word,
regenerate, save as a new project, open that one again, and export it with both renderers.
With --song, a copy of a new song's folder is prepared first, with the models installed on this
computer, and then goes the same way. Its saved project is opened again without any model.

The app opens a window for a few seconds, twice.

On Linux, give the folder with Protoke's tools (protoke, protoke-render) in place of the app. The same requests
and workflow then run without the window and the sandbox. Stand-ins for Python come first on PATH and write
down that they were called.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import acoustic_performance  # noqa: E402
import ipa_model  # noqa: E402

CONFIG = "Library/Application Support/protoke"
MISSING, FAILED = 3, 1


def profile(work):
    return ('(version 1)(allow default)(deny process-exec (regex #"/[Pp]ython[0-9.]*$"))'
            f'(allow process-exec (subpath "{os.path.realpath(work)}"))')


def clean_profile(work, models):
    """As on a Mac that only has the app: nothing of this person, of the checkout, of Homebrew or of a developer can be read."""
    away = [Path.home(), Path(__file__).resolve().parents[1].parent, "/opt/homebrew", "/usr/local", "/opt/local", "/Library/Frameworks/Python.framework",
            "/Library/Developer", "/Applications/Xcode.app", "/Applications/MacWhisper.app"]
    away += [volume for volume in Path("/Volumes").iterdir() if volume.is_dir() and not os.path.samefile(volume, "/")]
    # Where macOS itself puts a file that is about to replace one on another disk.
    temporary = [p for p in Path(os.path.realpath(work)).parents for p in [p / ".TemporaryItems"] if p.is_dir()]
    def rows(verb, what, paths):
        return f"({verb} {what} " + " ".join(f'(subpath "{os.path.realpath(p)}")' for p in paths) + ")"
    return "(version 1)(allow default)" + rows("deny", "file-read-data file-read-xattr file-write* process-exec", away) \
        + rows("allow", "file-read-data file-read-xattr file-write*", temporary) + rows("allow", "file-read-data file-read-xattr", models) + rows("allow", "file-read-data file-read-xattr file-write* process-exec", [work]) \
        + '(deny process-exec (regex #"/[Pp]ython[0-9.]*$"))'


def descendants(root):
    rows = [line.split(None, 2) for line in subprocess.run(["ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout.splitlines()]
    known, found = {str(root)}, []
    for _ in range(4):
        for row in rows:
            if len(row) == 3 and row[1] in known and row[0] not in known:
                known.add(row[0])
                found.append(row[2])
    return found


class Report:
    def note(self, name, passed, detail=""):
        self.rows.append({"check": name, "passed": bool(passed), "detail": detail})
        print(("ok   " if passed else "FAIL ") + name + (f": {detail}" if detail else ""), flush=True)
        if not passed:
            self.failures.append(name)

    def ask(self, path, body=None, **extra):
        done = subprocess.run(self.command(self.tool("protoke"), "studio", path, *(["-"] if body is not None else [])),
                              input=json.dumps(body) if body is not None else None, env={**self.environment, **extra},
                              capture_output=True, text=True, timeout=120)
        return done.returncode, json.loads(done.stdout or "null")


def stand_ins(folder, calls):
    """Programs named like Python that write down that they were called."""
    folder.mkdir()
    for name in ("python", "python3"):
        (folder / name).write_text(f'#!/bin/sh\necho "$0 $*" >> "{calls}"\nexit 1\n')
        (folder / name).chmod(0o755)
    return folder / "python3"


class Tools(Report):
    """A folder of Protoke's programs, on a system without the Mac app."""

    def __init__(self, folder, work):
        self.contents, self.work, self.failures, self.rows, self.clean = folder, work, [], [], False
        self.home, self.calls = work / "home", work / "python-was-called"
        self.home.mkdir()
        (work / "tmp").mkdir()
        kept = ("PATH", "LANG", "LC_ALL", "VK_ICD_FILENAMES", "XDG_RUNTIME_DIR", "SYSTEMROOT", "LOCALAPPDATA", "PATHEXT", "PROTOKE_ONNX_LIBRARY", "LD_LIBRARY_PATH", "PROTOKE_GPU_SOFTWARE", "PROTOKE_GPU_ADAPTER")
        stand_ins(work / "bin", self.calls)
        self.environment = {**{k: v for k, v in os.environ.items() if k in kept}, "HOME": str(self.home), "TMPDIR": str(work / "tmp"), "TMP": str(work / "tmp"), "TEMP": str(work / "tmp"),
                            "PATH": f"{work / 'bin'}:{os.environ['PATH']}", "PROTOKE_PYTHON": str(work / "bin/python3")}

    def tool(self, name):
        return self.contents / (name + (".exe" if os.name == "nt" else ""))

    def command(self, *arguments):
        return [*map(str, arguments)]


class Check(Report):
    def __init__(self, app, work, config, clean=False):
        self.contents, self.work, self.failures, self.rows, self.clean = app / "Contents", work, [], [], clean
        self.home, self.calls = work / "home", work / "python-was-called"
        (self.home / CONFIG).mkdir(parents=True)
        for name in ("face-presets.json", "render-usage.sqlite3"):
            if config and (config / name).is_file():
                shutil.copy2(config / name, self.home / CONFIG / name)
        self.profile = profile(work)
        if clean:
            self.leave_only(app)
            return
        stand_in = stand_ins(work / "bin", self.calls)
        self.environment = {**{k: v for k, v in os.environ.items() if not k.startswith(("PROTOKE_", "PYTHON"))}, "HOME": str(self.home),
                            "PATH": f"{stand_in.parent}:{os.environ['PATH']}", "PROTOKE_PYTHON": str(stand_in)}

    def leave_only(self, app):
        """A home folder with the app's models where it puts them, and the environment the Finder gives a program."""
        self.contents = self.work / "Applications/Protoke.app/Contents"
        self.contents.parent.parent.mkdir()
        subprocess.run(["cp", "-Rc", app, self.contents.parent], check=True)
        cache, hub = self.home / "Library/Caches/protoke", self.home / ".cache/huggingface"
        (cache / "models").mkdir(parents=True)
        hub.mkdir(parents=True)
        own = Path.home() / "Library/Caches/protoke"
        links = {hub / "hub": Path(os.environ.get("HF_HUB_CACHE") or Path.home() / ".cache/huggingface/hub"),
                 cache / "acoustic-pilot-e24": own / "acoustic-pilot-e24",
                 **{cache / "models" / name: own / "models" / name for name in ("UVR-MDX-NET-Inst_HQ_3.onnx", "ipa", "music-lyrics", "word-sounds")}}
        links = {link: real.resolve() for link, real in links.items() if real.exists()}
        for link, real in links.items():
            link.symlink_to(real)
        (self.work / "tmp").mkdir()
        self.environment = {"HOME": str(self.home), "CFFIXED_USER_HOME": str(self.home), "USER": "someone", "LOGNAME": "someone", "SHELL": "/bin/zsh",
                            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": str(self.work / "tmp")}
        # An installed model may itself be a link to where it was downloaded.
        self.profile = clean_profile(self.work, {place.resolve() for real in links.values() for place in (real, *(p for p in real.rglob("*") if real.name in ("ipa", "music-lyrics") and p.is_symlink()))})

    @property
    def speaks(self):
        """Whether the app brings its own eSpeak NG."""
        return (self.contents / "Helpers/espeak-ng").is_file()

    def tool(self, name):
        return self.contents / "MacOS" / name

    def command(self, *arguments):
        return ["sandbox-exec", "-p", self.profile, *map(str, arguments)]

    def opens(self, name, **extra):
        """Open the window, wait for its report and watch what it starts."""
        report, seen = self.work / f"{name}.json", set()
        with (self.work / f"{name}.log").open("w") as log:
            app = subprocess.Popen(self.command(self.contents / "MacOS/ProtokeMac"), stdout=log, stderr=log,
                                   env={**self.environment, "PROTOKE_CI_OPENED": str(report), **extra})
            try:
                started = time.monotonic()
                while not report.is_file() and app.poll() is None and time.monotonic() - started < 40:
                    seen.update(descendants(app.pid))
                    time.sleep(.05)
                opened = time.monotonic() - started
                while time.monotonic() - started < opened + 4 and app.poll() is None:
                    seen.update(descendants(app.pid))
                    time.sleep(.1)
                alive = app.poll() is None
            finally:
                app.terminate()
                app.wait(timeout=20)
        found = json.loads(report.read_text()) if report.is_file() else {}
        python = [line for line in seen if "python" in line.lower() or "app.py" in line]
        self.note(name, alive and found.get("serviceRunning") is False and found.get("performed", {}).get("defaults") == "native"
                  and set(found["performed"].values()) == {"native"} and not python,
                  f"{opened:.1f} s, {found or 'no report'}" + (f", started {python}" if python else ""))
        return found


def installed_models():
    """Where this person's models are, for a session with a home folder of its own."""
    home = Path.home()
    cache = home / ("Library/Caches/protoke" if sys.platform == "darwin" else ".cache/protoke")
    return {"HF_HUB_CACHE": os.environ.get("HF_HUB_CACHE") or str(home / ".cache/huggingface/hub"), "HF_HUB_OFFLINE": "1",
            "PROTOKE_MUSIC_MODEL_DIR": str(acoustic_performance.managed_root()), "PROTOKE_IPA_MODEL_DIR": str(ipa_model.managed_root()), "PROTOKE_E24_MODELS": str(cache), "PROTOKE_SEPARATION_MODEL_DIR": str(cache / "models"),
            **{key: os.environ[key] for key in ("PROTOKE_WORD_SOUNDS_DIR",) if key in os.environ}}


class Session:
    """`protoke studio --serve`, forbidden to run Python."""

    def __init__(self, check, models=False, offline=True):
        environment = {**check.environment, "TMPDIR": str(check.work / "tmp"),
                       **({} if check.clean else {"HF_HUB_CACHE": str(check.work / "no-models"), **(installed_models() if models else {})})}
        if not offline:
            environment.pop("HF_HUB_OFFLINE", None)
        (check.work / "tmp").mkdir(exist_ok=True)
        self.process = subprocess.Popen(check.command(check.tool("protoke"), "studio", "--serve"), env=environment,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.seen, self.memory = set(), 0

    def watch(self):
        self.seen.update(descendants(self.process.pid))
        rows = [line.split() for line in subprocess.run(["ps", "-axo", "pid=,ppid=,rss="], capture_output=True, text=True).stdout.splitlines()]
        known = {str(self.process.pid)}
        for _ in range(3):
            known |= {pid for pid, parent, _ in rows if parent in known}
        self.memory = max(self.memory, sum(int(size) for pid, _, size in rows if pid in known) / 1024)

    def ask(self, path, body=None):
        self.process.stdin.write(json.dumps({"path": f"api/{path}", **({} if body is None else {"body": body})}) + "\n")
        self.process.stdin.flush()
        row = json.loads(self.process.stdout.readline())
        if row["code"]:
            raise RuntimeError(f"{path}: {row['answer']}")
        return row["answer"]

    def finish(self, job):
        while (state := self.ask(f"status/{job}"))["status"] == "running":
            self.watch()
            time.sleep(.05)
        return state

    def open(self, song, **settings):
        started, kind = time.monotonic(), "project" if song.name == "Protoke.project.json" else "audio"
        self.job = self.ask("studio/prepare", {"tracks": [{kind: str(song)}], "recognise": True, "interruptible": True, "format": "landscape", "reuseJson": True, **settings})["jobId"]
        state = self.finish(self.job)
        if state["status"] != "review":
            raise RuntimeError(f"Not opened: {state['errors']}")
        self.stages = {row["stage"]: row["status"] for row in state["review"][0]["stages"]}
        return self.ask(f"studio/{self.job}/0/track"), time.monotonic() - started

    def studio(self, action, **body):
        return self.ask(f"studio/{action}", {"jobId": self.job, "track": 0, **body})

    def close(self):
        self.process.stdin.close()
        self.process.wait(20)


def whole(video):
    """Whether every frame has its own evenly spaced time, and how far apart picture and sound end."""
    def probe(*what):
        return json.loads(subprocess.run(["ffprobe", "-v", "error", *what, "-of", "json", str(video)], capture_output=True, text=True, check=True).stdout)
    times = sorted(row["pts"] for row in probe("-select_streams", "v", "-show_entries", "packet=pts")["packets"])
    steps = {b - a for a, b in zip(times, times[1:])}
    ends = [float(row["duration"]) for row in probe("-show_entries", "stream=duration")["streams"]]
    apart = 1000 * (max(ends) - min(ends))
    return len(steps) == 1 and 0 not in steps and len(ends) == 2 and apart < 17, f"{len(times)} frames, {len(set(times))} times, ends {apart:.1f} ms apart"


def workflow(check, source, number, renderers):
    """A prepared project or a new song, from opening it to two finished videos."""
    new = source.is_file()
    name, folder = f"{'song' if new else 'project'} {number + 1}", check.work / f"{'song' if new else 'project'}-{number}"
    shutil.copytree(source.parent if new else source, folder)
    session = Session(check, models=new)
    try:
        if new:
            speaks = not check.clean or check.speaks
            before, seconds = session.open(folder / source.name, director=True, face=True, compositionMode="hybrid", experimentalAcousticPilot=True, separateVocals=True,
                                           **({"experimentalWordSounds": True} if check.clean and speaks else {}))
            stages = session.stages
            check.note(f"{name}: prepared", all(stages.get(k) == "succeeded" for k in ("vocals", "recognition", "music"))
                       and stages.get("phonemes") == ("succeeded" if speaks else "runtime-absent") and (not check.clean or not speaks or stages.get("sounds") == "succeeded") and before.get("words"),
                       f"{seconds:.1f} s, {session.memory:.0f} MB at most with its helpers, {len(before.get('words') or [])} words, {stages}")
        else:
            # A folder that was never saved as a project holds a song with its timed words.
            project = folder / "Protoke.project.json"
            before, seconds = session.open(project if project.is_file() else next(p for p in folder.glob("*.wav") if p.with_suffix(".words.json").is_file()))
        words = before.get("words") or []
        check.note(f"{name}: opened", True, f"{seconds:.2f} s, {len(words)} words")
        look = dict(font="Georgia", lineCount=1, active="#f0e020")
        for position in (0, max([w["end"] for w in words] or [2]) / 2):
            session.studio("gpu-preview", position=position)
        started = time.monotonic()
        session.studio("gpu-preview", position=1, **look)
        check.note(f"{name}: lyrics changed in the preview", True, f"{1000 * (time.monotonic() - started):.0f} ms")
        if isinstance(check, Tools):
            shown = session.studio("portable-preview", position=1)
            check.note(f"{name}: the portable renderer has a scene to preview", Path(shown.get("recipe") or "none").is_file(), str(shown.get("fallback") or ""))
            session.studio("clip", position=1)
            session.finish(session.job)
            clip = next(iter(check.work.rglob("preview.mp4")), None)
            check.note(f"{name}: a proof clip", *(whole(clip) if clip else (False, "none was made")))
        directed = before["settings"].get("director")
        session.studio("director", director=bool(directed), compositionMode="hybrid")
        session.studio("gpu-preview", position=1, face=True, faceStyle="matrix", faceVisor="curved", visorPerformance="performer", **look)
        check.note(f"{name}: face changed in the preview", True)
        if directed:
            seed = session.studio("director", regenerate=True)["settings"]["directorSeed"]
            check.note(f"{name}: scenes regenerated", seed != before["settings"].get("directorSeed"), str(seed))
        for mode in ("word", "syllable", "adaptive"):
            session.studio("presentation", mode=mode)
        same = session.ask(f"studio/{session.job}/0/track").get("words")
        check.note(f"{name}: highlighting leaves the timing alone", [(w["start"], w["end"]) for w in same or []] == [(w["start"], w["end"]) for w in words])
        moved = None
        for index in range(len(words)):
            focus = session.studio("word-focus", word=index)["focus"]
            moved = (round(focus["low"] + .3 * (focus["high"] - focus["low"]), 3), round(focus["low"] + .7 * (focus["high"] - focus["low"]), 3))
            session.studio("word", word=index, start=moved[0], end=moved[1], revisit=True)
            break
        started, saved = time.monotonic(), check.work / f"saved-{name} – Zażółć"
        session.studio("project-save", destination=str(saved), accent="#2288cc")      # changed with the save itself
        check.note(f"{name}: saved", True, f"{time.monotonic() - started:.2f} s")
    finally:
        session.close()
    seen, session = session.seen, Session(check)
    try:
        after, seconds = session.open(saved / "Protoke.project.json")
        settings = after["settings"]
        right = settings["font"] == "Georgia" and settings["lineCount"] == 1 and settings["accent"].lower() == "#2288cc" and settings["faceVisor"] == "curved"
        check.note(f"{name}: opened again as it was left", right and (not directed or settings["directorSeed"] == seed), f"{seconds:.2f} s")
        kept = [(w["start"], w["end"]) for w in after.get("words") or []]
        check.note(f"{name}: the corrected word is kept", len(kept) == len(words) and (moved is None or min(abs(a - moved[0]) + abs(b - moved[1]) for a, b in kept) < .002))
        for renderer in renderers:
            changes = {"outputs": {"0": "keep"}, "renderer": renderer}
            if renderer == "compatibility":
                # It draws neither scenes nor automation, and says so. The song is opened once more without them.
                session.studio("discard")
                session.open(saved / "Protoke.project.json")
                session.studio("director", director=False, compositionMode="protogen")
                session.studio("automation-switch", preset="off")
                changes.update(visualMode="still")
            started, session.memory = time.monotonic(), 0
            session.studio("render", **changes)
            state = session.finish(session.job)
            video = Path((state["results"] or ["none"])[0]["path"] if state["results"] and isinstance(state["results"][0], dict) else (state["results"] or ["none"])[0])
            check.note(f"{name}: exported ({renderer})", state["status"] == "done" and video.is_file(), f"{time.monotonic() - started:.1f} s, {session.memory:.0f} MB at most with its helpers, {state['errors'] or video.name}")
            if video.is_file():
                check.note(f"{name}: every frame in time ({renderer})", *whole(video))
        parts = session.ask("implementations")
        text = json.dumps(parts)
        check.note(f"{name}: no part was done by Python", '"python"' not in text, text[:300])
    finally:
        session.close()
    python = [line for line in seen | session.seen if "python" in line.lower() or "app.py" in line]
    check.note(f"{name}: no Python process", not python, str(python[:2]) if python else "")


def batch(check, sources):
    """Projects exported together, stopped halfway and started again."""
    for number, source in enumerate(sources):
        shutil.copytree(source, check.work / f"batch-{number}")
    session = Session(check)
    try:
        files = [check.work / f"batch-{number}/Protoke.project.json" for number in range(len(sources))]
        session.job = session.ask("studio/prepare", {"tracks": [{"project": str(f)} for f in files], "interruptible": True, "format": "landscape", "reuseJson": True})["jobId"]
        state = session.finish(session.job)
        check.note("batch: opened", state["status"] == "review" and len(state["review"]) == len(files), str(state["errors"] or ""))
        session.studio("gpu-preview", position=1, accent="#dd3311")
        before = {p for f in files for p in f.parent.rglob("*")}
        session.studio("render", outputs={}, renderer="native")
        time.sleep(1.5)
        started = time.monotonic()
        session.studio("cancel")
        state = session.finish(session.job)
        left = [p.name for f in files for p in f.parent.rglob("*") if p not in before and p.suffix not in (".json", ".ass")]         # the lyric file is a result too
        check.note("batch: stopped, and nothing unfinished was left", state["status"] == "cancelled" and len(left) <= len(state["results"]),
                   f"{1000 * (time.monotonic() - started):.0f} ms, {state['status']}, {len(state['results'])} finished before, files {left}")
        session.studio("render", outputs={}, renderer="native")
        state = session.finish(session.job)
        videos = [Path(r["path"] if isinstance(r, dict) else r) for r in state["results"]]
        good = [whole(video) for video in videos]
        check.note("batch: started again and finished", state["status"] == "done" and len(videos) == len(files) and all(ok for ok, _ in good), f"{state['errors'] or [text for _, text in good]}")
        told = json.dumps(check.ask("api/diagnostics")[1], ensure_ascii=False)
        names = [str(check.home), str(check.work), str(Path.home()), Path.home().name, "Moved – ż"]
        check.note("the diagnostics name no file or folder", not any(name in told for name in names), f"{len(told)} characters")
    finally:
        session.close()


def silence(path):
    with wave.open(str(path), "wb") as sound:
        sound.setparams((1, 2, 8000, 0, "NONE", ""))
        sound.writeframes(bytes(16000))


def workflows(check, options):
    for number, project in [*enumerate(options.project), *enumerate(options.song)]:
        try:
            workflow(check, project, number, options.renderers)
        except (RuntimeError, KeyError, StopIteration, subprocess.SubprocessError) as problem:
            check.note(f"{project.name}: the workflow", False, repr(problem)[:400])
    if options.batch:
        try:
            batch(check, options.batch)
        except (RuntimeError, KeyError, subprocess.SubprocessError) as problem:
            check.note("batch: the workflow", False, repr(problem)[:400])


def tools(check, options):
    """What the tools answer on their own, then the same workflows."""
    songs = check.work / "songs"
    songs.mkdir()
    silence(songs / "Song.wav")
    (songs / "Song.txt").write_text("la la\n")
    for path, body in [("api/defaults", None), ("api/face/presets", {}), ("api/face/preview", {}), ("api/stats", None), ("api/analysis-capabilities", None),
                       ("api/render-capabilities", None), ("api/studio/component-status", {}), ("api/diagnostics", None), ("api/expand", {"path": str(songs), "kind": "audioFolder"})]:
        check.note(f"native: {path}", check.ask(path, body)[0] == 0)
    code, found = check.ask("api/diagnostics/fixture", {})
    checks = (found or {}).get("report", {}).get("fixture", {})
    check.note("the built-in checks pass", checks and set(checks.values()) <= {"passed", "unavailable"} and checks["encodeAndMux"] == checks["cancel"] == "passed", str(checks or found))
    code, found = check.ask("api/assets", {"files": [str(songs / "Song.wav")]})
    check.note("a song's lyrics are found", code == 0 and found["items"][0].get("lyrics") == str(songs / "Song.txt"))
    workflows(check, options)
    never_called(check)
    return check


def never_called(check):
    check.note("the stand-in for Python was never called", not check.calls.exists(), check.calls.read_text() if check.calls.exists() else "")


def finish(check, options):
    if options.output:
        options.output.write_text(json.dumps({"checks": check.rows, "failures": check.failures}, indent=1, ensure_ascii=False) + "\n")
    print(f"{len(check.rows) - len(check.failures)} of {len(check.rows)}")
    return bool(check.failures)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--config", type=Path)
    parser.add_argument("--project", type=Path, action="append", default=[])
    parser.add_argument("--song", type=Path, action="append", default=[])
    parser.add_argument("--renderers", nargs="+", default=["native", "compatibility"], choices=["native", "compatibility"])
    parser.add_argument("--clean", action="store_true", help="also hide this home folder, every other disk, Homebrew and the developer tools")
    parser.add_argument("--batch", type=Path, action="append", default=[], help="a project to export together with the others given")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=options.work, prefix="native-only-") as folder:
        work = Path(folder)
        if options.app.suffix != ".app":
            return finish(tools(Tools(options.app.resolve(), work), options), options)
        check = Check(options.app.resolve(), work, options.config, options.clean)
        blocked = subprocess.run(check.command("/usr/bin/env", sys.executable, "-c", "print(1)"), capture_output=True, text=True)
        check.note("Python cannot be run here", blocked.returncode and not blocked.stdout, blocked.stderr.strip()[-80:])

        if options.clean:
            seen = [str(p) for p in (Path.home() / "Library/Application Support/protoke/face-presets.json", Path(__file__).resolve(), Path("/opt/homebrew/bin/ffmpeg"), Path("/usr/bin/python3"))
                    if p.exists() and subprocess.run(check.command("/bin/cat", p), capture_output=True).returncode == 0 and "bin/python" not in str(p)]
            check.note("nothing of this person or of the checkout can be read", not seen, str(seen) if seen else "")
        left = [str(p.relative_to(check.contents)) for p in check.contents.rglob("*") if p.suffix in (".py", ".pyc", ".pyz") or p.name == "Backend" or p.name.lower().startswith("python")]
        check.note("the app contains no Python", not left, str(left[:3]) if left else "")
        found = check.opens("window")
        check.note("the window has no Python service", found.get("nativeOnly") is True)

        songs = work / "songs"
        songs.mkdir()
        silence(songs / "Song.wav")
        (songs / "Song.txt").write_text("la la\n")
        native = [("api/defaults", None), ("api/face/presets", {}), ("api/face/preview", {}), ("api/stats", None),
                  ("api/face/save", {"name": "Check", "dials": {}}), ("api/face/delete", {"name": "Check"}),
                  ("api/analysis-capabilities", None), ("api/render-capabilities", None), ("api/studio/component-status", {}),
                  ("api/studio/acoustic-cache", {}), ("api/implementations", None), ("api/diagnostics", None), ("api/diagnostics/fixture", {}),
                  ("api/assets", {"files": [str(songs / "Song.wav")]}), ("api/expand", {"path": str(songs), "kind": "audioFolder"})]
        answers = {}
        for path, body in native:
            code, answers[path] = check.ask(path, body)
            check.note(f"native: {path}", code == 0)
        check.note("a song's lyrics are found", (answers["api/assets"] or {}).get("items", [{}])[0].get("lyrics") == str(songs / "Song.txt"))
        if options.config:
            own = json.loads((options.config / "face-presets.json").read_text())
            rows = {row["name"]: row["dials"] for row in answers["api/face/presets"]["presets"]}
            saved = own.get("presets", own)
            saved = {row["name"]: row["dials"] for row in saved} if isinstance(saved, list) else saved
            wrong = [name for name, dials in saved.items() if rows.get(name) != (dials.get("dials", dials))]
            check.note("saved faces are exact", saved and not wrong, f"{len(saved)} faces" + (f", different: {wrong}" if wrong else ""))

        for path in ("render", "clip", "gpu-preview", "word", "look", "director", "artwork", "project-save", "timing-source"):
            code, answer = check.ask(f"api/studio/{path}", {})
            check.note(f"a queue that is not there: {path}", code == FAILED and "queue is unavailable" in (answer or {}).get("error", ""), (answer or {}).get("error"))
        code, answer = check.ask("api/studio/look-clip", {})
        check.note("said to be missing: look-clip", code == MISSING and "not possible in this version" in (answer or {}).get("error", ""), (answer or {}).get("error"))
        checks = (answers["api/diagnostics/fixture"] or {}).get("report", {}).get("fixture", {})
        check.note("the built-in checks pass", checks and set(checks.values()) <= {"passed", "unavailable"} and checks["encodeAndMux"] == checks["cancel"] == "passed", str(checks))
        code, answer = check.ask("api/studio/prepare", {})
        check.note("preparing nothing is refused in its own words", code == FAILED and answer["error"], answer["error"])
        status = answers["api/studio/component-status"]
        check.note("installed models are found" if options.clean else "an optional part that is absent", status["speech"]["ready"] is options.clean and "error" not in {k for k, v in status["speech"].items() if v})
        if options.clean:
            session = Session(check)
            try:
                state = session.ask("studio/component-setup", {"component": "acoustic", "confirmed": True})
                while state.get("running"):
                    time.sleep(.1)
                    state = session.ask("studio/component-status", {})["acoustic"]
                log = " ".join(state.get("log") or [])
                if check.speaks:
                    check.note("the app's own eSpeak NG completes acoustic recognition", state.get("ready") and not state.get("error") and "eSpeak NG already installed" in log and str(check.contents) in (state.get("espeak") or ""), f"{log} | {state.get('error')} | {state.get('espeak')}")
                else:
                    check.note("without eSpeak NG the music model is still set up", "Music-lyrics model already downloaded" in log and "word timing uses them" in (state.get("error") or ""), f"{log} | {state.get('error')}")
            finally:
                session.close()
        code, answer = check.ask("api/face/save", {"name": "", "dials": {}})
        check.note("a genuine failure", code == FAILED and answer["error"], answer["error"])
        workflows(check, options)
        never_called(check)
    return finish(check, options)


if __name__ == "__main__":
    sys.exit(main())
