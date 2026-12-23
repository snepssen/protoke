"""Prepare new songs with the native studio and with the Python service, and compare what each made of them.

    python scripts/preparation_oracle.py --app Protoke.app --work EMPTY_FOLDER [--shared-cache] [--cache FOLDER] [--cases NAME...] AUDIO_OR_PROJECT...

Each case copies a song's folder once for each side, changes it as the case says, and has both
prepare it from scratch: recognition, music-aware timing, sounds inside words, the acoustic pilot,
the musical analyses. The state of the queue with its log and stage records, the studio's answer
for the song, the files written beside it and a saved project must then be the same. Some cases go
on with the song of the case before: prepared again, after corrections by hand, as a saved project.

Without --shared-cache each side analyses everything itself. With it the native side comes second
and finds the service's results, which shows that both keep them under the same names. The native
side runs with Python forbidden. --app must hold the tool to check, because the recognisers are
beside it. The first song of a cold run takes a minute or more a side; --cache makes later ones quick.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
from prepared_song_oracle import differences  # noqa: E402
from session_oracle import Native, Pair, Python  # noqa: E402

#: What two runs never share: how long steps took, the random colours, and when a cache was filled.
RUN = {"colour_seed", "colourSeed", "projectId", "created", "seconds", "elapsed", "peakRSSBytes", "startupHighWaterBytes"}
#: Fingerprints of measurements that agree to the last digits only; music_oracle.py compares those.
MEASURED = {"signature", "evidence", "analysisSHA256"}

DIRECTOR = {"director": True, "directorSeed": 77, "face": True, "compositionMode": "hybrid"}
WRITTEN = "Somebody told me to listen\n\n[Chorus]\nMaybe one more, maybe one more time\nNobody knows the words (yet)\nLa la la"


def beside(audio, suffix, value):
    audio.with_suffix(suffix).write_text(value if isinstance(value, str) else json.dumps(value), encoding="utf-8")


def bad_transcript(audio):
    beside(audio, ".words.json", [{"text": "late", "start": 5000.0, "end": 5001.0}])


def transcript(audio):
    beside(audio, ".words.json", [{"text": w, "start": 1.0 + i * .5, "end": 1.4 + i * .5} for i, w in enumerate("one two three four five six".split())])


def wrong_stem(audio):
    """A voice of another length beside the song."""
    with wave.open(str(audio.with_name(audio.stem + " (Vocals).wav")), "wb") as out:
        out.setnchannels(1), out.setsampwidth(2), out.setframerate(48000)
        out.writeframes(b"\x01\x00" * 48000)


#: What changes in the song's folder, and what is asked for.
CASES = {
    "plain": (None, {}),
    "pilot": (None, {"experimentalAcousticPilot": True}),
    "director": (None, {**DIRECTOR, "waveform": "center"}),
    "pasted": (None, {"track": {"lyricsText": WRITTEN}}),
    "pasted-pilot": (None, {"track": {"lyricsText": WRITTEN}, "experimentalAcousticPilot": True}),
    "sheet": (lambda a: beside(a, ".txt", WRITTEN), {}),
    "lyric-free": (None, {"recognise": False}),
    "lyric-free-director": (None, {"recognise": False, **DIRECTOR}),
    "transcript": (transcript, {}),
    "bad-transcript": (bad_transcript, {}),
    "wrong-stem": (wrong_stem, {}),
    "party": (None, {"visualMode": "party", "extremeMode": True, "waveform": "side", "bpm": "118"}),
    "onnx": (None, {"engine": "onnx-parakeet"}),
    # The same model on both sides. Their voices agree to about -50 dB, so measurements may differ in the last digits.
    "separated": (None, {"separateVocals": True, "separationQuality": "smooth"}),
    "two-stem": (None, {**DIRECTOR, "stemMode": "two-stem"}),
    # These go on with the song of the case before.
    "again": ("same", {}),
    "edited": ("same", {"edit": True}),
    "edited-pilot": ("same", {"experimentalAcousticPilot": True}),
    "edited-pasted": ("same", {"track": {"lyricsText": WRITTEN}}),
    "recognise-again": ("same", {"reuseJson": False}),
    "project": ("project", {}),
    "project-pasted": ("project", {"track": {"lyricsText": WRITTEN}}),
    "project-pilot": ("project", {"experimentalAcousticPilot": True}),
    # These have a queue of their own.
    "batch": ("batch", {}),
    "cancel": ("cancel", {}),
}


def settled(value, key=""):
    """The value without what two runs never share. Log lines keep no times."""
    if isinstance(value, dict):
        return {k: settled(v, k) for k, v in sorted(value.items()) if k not in RUN and not k.endswith("_s") and not (k in MEASURED and isinstance(v, str))}
    if isinstance(value, list):
        return [settled(v, key) for v in value if not (key == "log" and re.search("Loading (mlx-community/|nemo-)", v))]
    return re.sub(r"\d+\.\d+ s\b", "N s", value.replace(" (native):", ":")) if isinstance(value, str) and key in ("log", "detail") else value


def tree(root):
    return {str(p.relative_to(root)): p for p in sorted(root.rglob("*")) if p.is_file() and not p.name.startswith("._")}


def pixels(path):
    """A picture's size and colours: each side compresses it in its own way."""
    row = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgba", "-"], stdout=subprocess.PIPE, check=True)
    return row.stdout


def app_settings(side):
    """What the app sends with every song: its defaults, and the wish to use saved words."""
    dropped = {"formats", "motionDefaults", "motionOptions", "engines", "separators", "facePlacements", "faceStyles", "faceExpressions", "faceDials",
               "facePlacementRatios", "visorProfiles", "directorProfiles", "fonts", "ffmpeg", "ffmpegHint"}
    answer = json.loads(re.sub(r"(-?\d+)\.0\b", r"\1", json.dumps(side.ask("defaults")[1])))   # as Swift writes numbers
    return {**{k: v for k, v in answer.items() if k not in dropped}, "motionControls": {**answer["motionDefaults"], "lights": False}, "reuseJson": True}


class Run:
    def __init__(self, pair, options, common):
        self.pair, self.options, self.common = pair, options, common
        self.logged, self.seconds, self.songs = 0, [], 0
        self.song = self.track = self.saved = None

    def copied(self, source, change=None):
        self.song = f"song-{self.songs}"
        self.songs += 1
        for name in self.pair.sides:
            folder = self.pair.work / name / self.song
            shutil.copytree(source.parent, folder)
            if callable(change):
                change(folder / source.name)
        return {"project" if source.name == "Protoke.project.json" else "audio": f"@/{self.song}/{source.name}"}

    def queue(self, label, tracks, asked, until=None):
        """Has each side prepare the songs, one after the other so that no model is loaded twice, and compares the queues."""
        pair, song = self.pair, self.song
        pair.jobs[song], took, states = {}, {}, {}
        for name, side in pair.sides.items():
            started = time.perf_counter()
            body = json.loads(json.dumps({**self.common, "recognise": True, "interruptible": True, "format": "landscape", "separateVocals": False, **asked, "tracks": tracks})
                              .replace('"@/', f'"{pair.work / name}/'))
            code, answer = side.ask("studio/prepare", body)
            if code:
                states[name] = {"status": "refused", "log": [], **answer}
                continue
            pair.jobs[song][name] = job = answer["jobId"]
            states[name] = self.waited(side, job, until)
            took[name] = round(time.perf_counter() - started, 2)
        self.compare_states(label, states)
        self.seconds.append({"case": label, **took})
        stages = (states["native"].get("review") or [{}])[0].get("stages") or []
        print(f"{label}: {states['native']['status']}, " + ", ".join(f"{r['stage']} {r['status']}" for r in stages) + f"  ({took.get('python')} s Python, {took.get('native')} s native)", flush=True)
        return states

    def waited(self, side, job, until=None):
        started = time.perf_counter()
        while (state := side.ask(f"status/{job}")[1])["status"] == "running":
            if until and until(state):
                side.ask("studio/cancel", {"jobId": job})
                until = None
            time.sleep(.02)
            if time.perf_counter() - started > 900:
                raise SystemExit(f"Preparing took too long ({state['stage']}).")
        return state

    def compare_states(self, label, states):
        cleaned = {name: self.pair.clean(name, {k: v for k, v in state.items() if k not in ("id", "items")}) for name, state in states.items()}
        logs = {name: self.settled(state.pop("log"), "log") for name, state in cleaned.items()}
        self.compared(label, cleaned, "state")
        if logs["python"] != logs["native"]:
            self.logged += 1
            print(f"log of {label}:", *(f"  - {line}" for line in logs["python"] if line not in logs["native"]),
                  *(f"  + {line}" for line in logs["native"] if line not in logs["python"]), sep="\n")

    def results(self, label, index=0):
        """The studio's answer for a song, the files beside it and the project it is saved as."""
        pair, song = self.pair, self.song
        self.compared(label, {name: pair.clean(name, side.ask(f"studio/{pair.jobs[song][name]}/{index}/track")[1]) for name, side in pair.sides.items()}, "song")
        self.files(label, song, "files beside the song")
        self.saved = f"saved-{len(self.seconds)}-{index}"
        answers = pair.ask("studio/project-save", {"track": index, "destination": f"@/{self.saved}"}, song=song, label="project-save")
        if not any(code for code, _ in answers.values()):
            self.files(label, self.saved, "saved project")

    def settled(self, value, key=""):
        value = settled(value, key)
        return as_new(value) if self.options.shared_cache else value

    def compared(self, label, values, what):
        found = differences(self.settled(values["python"]), self.settled(values["native"]))
        self.pair.note(what, "\n      ".join(found[:8]) or None, label)

    def files(self, label, folder, what):
        """The same files, with the same bytes, or the same values if they are JSON."""
        pair = self.pair
        trees = {name: tree(pair.work / name / folder) for name in pair.sides}
        a, b = trees["python"], trees["native"]
        found = [f"only {'Python' if n in a else 'native'} wrote {n}" for n in sorted(a.keys() ^ b.keys())]
        for name in sorted(a.keys() & b.keys()):
            one, two = a[name].read_bytes(), b[name].read_bytes()
            if one == two or name == "Prepared/Arrays.bin" and len(one) == len(two) or name.endswith(".png") and pixels(a[name]) == pixels(b[name]):
                continue
            if not name.endswith(".json"):
                found.append(f"{name} differs")
                continue
            one, two = (self.settled(pair.clean(side, json.loads(text))) for side, text in (("python", one), ("native", two)))
            for value in (one, two) if name == "Protoke.project.json" else ():
                value.pop("id", None)
                for asset in value["assets"].values():    # each of these files is compared by itself
                    if asset["path"].endswith((".json", ".png", ".bin")):
                        asset.pop("sha256", None), asset.pop("size", None)
            for value in (one, two) if name == "Prepared/Song.json" else ():
                for row in value["files"].values():
                    row.pop("sha256", None), row.pop("bytes", None)
            found += [f"{name}{line}" for line in differences(one, two)][:6]
        pair.note(what, "\n      ".join(found[:12]) or None, label)

    def case(self, source, name):
        change, asked = CASES[name]
        asked, label = dict(asked), f"{source.parent.name if source.name == 'Protoke.project.json' else source.stem} · {name}"
        track = asked.pop("track", {})
        if change == "batch":
            return self.batch(source, label)
        if change == "cancel":
            return self.cancel(source, label)
        if change == "project":
            self.song = self.saved
            self.track = {"project": f"@/{self.saved}/Protoke.project.json"}
        elif change != "same":
            self.track = self.copied(source, change)
        elif asked.pop("edit", False):
            for word, start, end in ((1, .31, .72), (2, .8, 1.3), (4, None, None)):
                body = {"track": 0, "word": word, "revisit": True, **({"start": start, "end": end} if end else {"leaveUntimed": True})}
                self.pair.ask("studio/word", body, song=self.song, label="corrected word")
        states = self.queue(label, [{**self.track, **track}], asked)
        if states["python"]["status"] == states["native"]["status"] == "review":
            self.results(label)

    def batch(self, source, label):
        """Three songs with an album sheet; one is broken, one is a second copy of the first."""
        track = self.copied(source)
        for name in self.pair.sides:
            folder = self.pair.work / name / self.song
            (folder / "broken.wav").write_bytes(b"RIFF not a song")
            shutil.copyfile(folder / source.name, folder / ("Second" + source.suffix))
            (folder / "album.txt").write_text(f"# {source.stem}\n{WRITTEN}\n\n# Second\nSomething else is sung here\nand here\n", encoding="utf-8")
        states = self.queue(label, [track, {"audio": f"@/{self.song}/broken.wav"}, {"audio": f"@/{self.song}/Second{source.suffix}"}], {"lyricsFile": f"@/{self.song}/album.txt"})
        for index in (0, 2):
            if all((row.get("review") or [None] * 3)[index]["state"] == "ready" for row in states.values()):
                self.results(f"{label} {index}", index)

    def cancel(self, source, label):
        """Stopped while the music model runs, then taken up again."""
        track = self.copied(source)
        self.stopped = self.queue(label, [track], {}, until=lambda state: state["stage"] in ("acoustic", "articulation"))
        states = {name: state for name, state in self.stopped.items()}
        if any(state["status"] != "prepareCancelled" for state in states.values()):
            self.pair.failures.append(f"{label}: it was not stopped: { {name: state['status'] for name, state in states.items()} }")
        states = {}
        for name, side in self.pair.sides.items():
            job = self.pair.jobs[self.song][name]
            code, answer = side.ask("studio/retry-prepare", {"jobId": job, "track": 0})
            states[name] = self.waited(side, job) if not code else {"status": "refused", "log": [], **answer}
        self.compare_states(label + " and again", states)
        if all(state["status"] == "review" for state in states.values()):
            self.results(label + " and again")


def as_new(value):
    """A result taken from the other side's cache, told as if it was made now."""
    if isinstance(value, dict):
        value = {k: as_new(v) for k, v in value.items() if k != "music_cache_hit"}
        return {**value, "status": "succeeded", "detail": ""} if str(value.get("detail", "")).startswith("From an earlier") else value
    if isinstance(value, list):
        return [as_new(v) for v in value if not (isinstance(v, str) and FRESH.search(v))]
    return "succeeded" if value == "reused" else value


FRESH = re.compile("Transcribing |Decoding audio|Loading the speech model|Transcript saved|Acoustic stage N s|Reusing recognition")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("songs", nargs="+", type=Path)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--cases", nargs="+", choices=CASES, default=["plain", "again"])
    parser.add_argument("--shared-cache", action="store_true")
    parser.add_argument("--cache", type=Path, help="a cache folder of an earlier run: each side starts with its own copy")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    options.work.mkdir(parents=True, exist_ok=True)
    if any(options.work.iterdir()):
        raise SystemExit("The work folder must be empty.")
    work = Path(os.path.realpath(options.work))
    for name in ("python", "native"):
        (work / name / "tmp").mkdir(parents=True)
        (work / name / "Library/Caches").mkdir(parents=True)
        if options.cache and (name == "python" or not options.shared_cache):
            shutil.copytree(options.cache, work / name / "Library/Caches/protoke", symlinks=True)
        # The installed separation models, so that neither side downloads any.
        models = work / name / "Library/Caches/protoke/models"
        models.mkdir(parents=True, exist_ok=True)
        for file in (Path.home() / "Library/Caches/protoke/models").iterdir():
            if file.is_file() and not (models / file.name).exists():
                (models / file.name).symlink_to(file)
    if options.shared_cache:
        (work / "native/Library/Caches").rmdir()
        (work / "native/Library/Caches").symlink_to(work / "python/Library/Caches")
    app = options.app.resolve()
    python = Python(app, work / "python")
    native = Native(app / "Contents/MacOS/protoke", python.service.environment, work / "native")
    pair = Pair({"python": python, "native": native}, work)
    common = app_settings(python)
    pair.note("defaults", next(iter(differences(settled(common), settled(app_settings(native)))), None))
    run = Run(pair, options, common)
    try:
        for source in options.songs:
            for name in options.cases:
                run.case(source, name)
    finally:
        python.close()
        native.close()
    if native.alarm.is_file():
        pair.failures.append("Python was started: " + native.alarm.read_text()[:400])
    for label, row in pair.count.items():
        print(("ok   " if not row["different"] else "FAIL ") + f"{label}: {row['compared'] - row['different']} of {row['compared']}")
    print(f"{len(run.seconds)} preparations, {len(pair.failures)} differences, {run.logged} logs differ")
    print(*(f[:1500] for f in pair.failures[:20]), sep="\n")
    if options.output:
        options.output.write_text(json.dumps({"compared": pair.count, "logsDifferent": run.logged, "seconds": run.seconds, "failures": pair.failures}, indent=1, ensure_ascii=False) + "\n")
    return bool(pair.failures)


if __name__ == "__main__":
    raise SystemExit(main())
