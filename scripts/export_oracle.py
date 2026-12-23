"""Export prepared projects with the native studio and with the Python service, and compare the videos.

    python scripts/export_oracle.py --app Protoke.app --tool PROTOKE --work EMPTY_FOLDER [--only NAMES] [--python] PROJECT...

Every case opens the project again, applies a look and exports it on both sides: the native
renderer, FFmpeg Compatibility with each kind of motion, a renderer whose encoder fails, one that
fails altogether, each way to treat an existing file, a proof clip, and an export that is stopped
and started again. Compared are the answers, the files beside the video, the number of frames and
their times, both streams' ends, the sound and the pictures. A picture may differ only where the
hardware encoder does, which is reported as the lowest PSNR. With beat motion FFmpeg itself does not
repeat: the same command on the same files gives other frames each time, because its timed commands
race its filter threads. For those what FFmpeg was given is compared, every argument and every file.
The native side runs with Python forbidden, as in session_oracle.py.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

from session_oracle import Native, Pair, Python, compare, opened, picture

FLAT = {"compositionMode": "legacy", "director": False, "automationPreset": "off", "automationRoutes": None}
FACE = {"face": True, "faceStyle": "matrix", "faceExpression": "visor", "visorPerformance": "performer", "faceScale": .62}
MOTION = {"enabled": ["bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"], "frame": True, "frameStrength": 1, "frameSpeed": 1,
          "lights": True, "lightsStrength": .8, "lightsSpeed": 1, "hue": True, "hueStrength": .7, "hueSpeed": 1}
#: Nothing a project had switched on by itself is left in a case that is about something else.
PLAIN = {"visualMode": "still", "waveform": "off", "face": False, "extremeMode": False, "motionControls": None, "automationPreset": "off", "automationRoutes": None}
CASES = {
    "artwork": ({"compositionMode": "artwork", "director": False}, "automatic"),
    "curved": ({"compositionMode": "protogen", "director": False, **FACE, "faceVisor": "curved"}, "native"),
    "hybrid": ({"compositionMode": "hybrid", "director": False, **FACE, "waveform": "bottom", "lineCount": 1}, "automatic"),
    "director": ({"compositionMode": "hybrid", "director": True, "directorSeed": 77, **FACE, "faceVisor": "curved"}, "automatic"),
    "compatible-artwork": ({"compositionMode": "artwork", "director": False, "artworkFraming": "fit"}, "compatibility"),
    "compatible-protogen": ({"compositionMode": "protogen", "director": False, **FACE, "faceVisor": "curved"}, "compatibility"),
    "compatible-ambient": ({**FLAT, "visualMode": "ambient", "waveform": "side"}, "compatibility"),
    "compatible-shuffle": ({**FLAT, "visualMode": "party", "partyEffect": "shuffle", "waveform": "center"}, "automatic"),
    "compatible-extreme": ({**FLAT, "visualMode": "party", "extremeMode": True, "partyEffect": "vhs", "waveform": "bottom", **FACE}, "automatic"),
    "compatible-controls": ({**FLAT, "visualMode": "party", "partyEffect": "crest", "motionControls": {**MOTION, "frameSpeed": 2}}, "compatibility"),
    "compatible-slow": ({**FLAT, "visualMode": "party", "partyEffect": "shuffle", "motionControls": {**MOTION, "frameSpeed": .5, "enabled": ["wave", "roll", "stretch"]}}, "compatibility"),
    "native-refused": ({**FLAT, "visualMode": "party", "partyEffect": "bounce"}, "native"),
    "director-compatible": ({"compositionMode": "artwork", "director": True}, "compatibility"),
    "encoder-fails": ({"compositionMode": "artwork", "director": False}, "automatic"),
    "renderer-fails": ({"compositionMode": "protogen", "director": False, **FACE, "faceVisor": "curved"}, "automatic"),
    "renderer-fails-native": ({"compositionMode": "artwork", "director": False}, "native"),
}
FAILING = {"encoder-fails": "encoder", "renderer-fails": "all", "renderer-fails-native": "all"}
FFMPEG, FFPROBE = (shutil.which(name, path="/opt/homebrew/opt/ffmpeg-full/bin:/opt/homebrew/bin:" + os.environ["PATH"]) for name in ("ffmpeg", "ffprobe"))


#: Stands in for FFmpeg, and notes what a graph with timed commands was given before it runs it.
RECORDER = """#!/bin/sh
'''exec' "{python}" -I "$0" "$@"
'''
import hashlib, json, os, re, sys
given = sys.argv[1:]
if any("sendcmd=f=" in part for part in given):
    files, names = [], {{}}
    def named(found):
        path = found.group(0).replace("\\\\", "")
        if not os.path.isfile(path):
            return "OUTPUT"
        files.append(hashlib.sha256(open(path, "rb").read()).hexdigest())
        return "FILE"
    parts = [named(re.match(".*", part)) if part.startswith("/") else re.sub(r"/(?:\\\\.|[^,;:'\\[\\]])+", named, part) for part in given]
    with open(os.environ["TMPDIR"].rstrip("/") + "/ffmpeg.jsonl", "a") as log:
        log.write(json.dumps([parts, files]) + "\\n")
os.execv("{ffmpeg}", ["{ffmpeg}", *given])
"""


def recorded(folder):
    """What FFmpeg was given since the last time this was asked."""
    path = folder / "tmp/ffmpeg.jsonl"
    rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
    path.unlink(missing_ok=True)
    return rows


def facts(video):
    """Frame count, their times, both ends, and a checksum of each decoded stream."""
    rows = json.loads(subprocess.run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height,r_frame_rate,pix_fmt,color_space,sample_rate,nb_frames,duration",
                                      "-show_entries", "packet=pts,stream_index", "-of", "json", video], capture_output=True, check=True).stdout)
    streams = {row["codec_type"]: row for row in rows["streams"]}
    times = sorted(p["pts"] for p in rows["packets"] if p["stream_index"] == 0)
    sums = subprocess.run([FFMPEG, "-v", "error", "-i", video, "-map", "0", "-f", "streamhash", "-hash", "md5", "-"], capture_output=True, text=True, check=True).stdout
    sums = {line.split(",")[1]: line.split("=")[1] for line in sums.splitlines()}
    return {"streams": streams, "frames": len(times), "unique": len(set(times)), "steps": len({b - a for a, b in zip(times, times[1:])}),
            "gap": abs(float(streams["video"]["duration"]) - float(streams["audio"]["duration"]))}, sums


def psnr(a, b):
    text = subprocess.run([FFMPEG, "-i", a, "-i", b, "-lavfi", "[0:v][1:v]psnr", "-f", "null", "-"], capture_output=True, text=True, check=True).stderr
    return float(re.search(r"min:(\S+)", text).group(1))


def waited(side, job, until=lambda state: False):
    limit = time.monotonic() + 900
    while (state := side.ask(f"status/{job}")[1])["status"] == "running" and not until(state):
        time.sleep(.02)
        if time.monotonic() > limit:
            raise SystemExit("An export took too long.")
    return state


def tidy(folder):
    return sorted(p.name for p in folder.iterdir() if p.name.startswith(".protoke"))


class Exports:
    def __init__(self, pair, song, manifest):
        self.pair, self.song, self.manifest, self.rows, self.original = pair, song, manifest, [], {}
        self.folders = {name: (pair.work / name / song) for name in pair.sides}
        self.before = {name: {p.name for p in folder.iterdir()} for name, folder in self.folders.items()}
        self.prepared = json.loads(next((self.folders["python"] / "Prepared").glob("Song.json")).read_bytes())

    def open(self, look=None):
        """Opens the project, first giving it a look: its kind of motion is chosen before it is prepared."""
        for folder in self.folders.values() if look else ():
            path = folder / "Protoke.project.json"
            data = json.loads(self.original.setdefault(path, path.read_bytes()))
            data["settings"].update(look)
            path.write_text(json.dumps(data, ensure_ascii=False))
            for kept in folder.glob("*.visual.json"):
                saved = json.loads(self.original.setdefault(kept, kept.read_bytes()))
                saved["settings"].update({k: v for k, v in look.items() if k in saved["settings"]})
                kept.write_text(json.dumps(saved))
        return opened(self.pair, self.song, self.manifest, not self.prepared["analysis"]["lyricFree"])

    def close(self):
        self.pair.ask("studio/discard", {}, self.song)
        self.pair.jobs.pop(self.song)

    def render(self, label, **body):
        """Starts both, one after the other so that they do not compete, and compares how they end."""
        states, ends = {}, {}
        for name, side in self.pair.sides.items():
            started = time.perf_counter()
            job = self.pair.jobs[self.song][name]
            code, answer = side.ask("studio/render", {"jobId": job, "track": 0, **body})
            state = waited(side, job) if not code else {"error": answer.get("error")}
            states[name] = self.pair.clean(name, {k: v for k, v in state.items() if k not in ("id", "log", "items")})
            ends[name] = round(time.perf_counter() - started, 2)
            self.pair.seconds[name].setdefault(label, []).append(ends[name])
        found = compare(states["python"], states["native"])
        self.pair.note("ending", found and f"{found} {[s.get('errors') for s in states.values()]}", label)
        return states["native"], ends

    def files(self, label, seconds):
        made = {name: {p.name: p for p in folder.iterdir() if p.name not in self.before[name]} for name, folder in self.folders.items()}
        a, b = made["python"], made["native"]
        self.pair.note("files", f"{sorted(a)} against {sorted(b)}" if a.keys() != b.keys() else
                       next((f"{n} differs" for n in a if not n.endswith(".mp4") and a[n].read_bytes() != b[n].read_bytes()), None), label)
        for name in sorted(a.keys() & b.keys()):
            if name.endswith(".mp4"):
                self.video(label, a[name], b[name], seconds)
        for tree in made.values():
            for path in tree.values():
                shutil.rmtree(path) if path.is_dir() else path.unlink()

    def video(self, label, a, b, seconds):
        (one, sums), (two, others) = facts(a), facts(b)
        self.pair.note("video", compare(one, two), label)
        length = float(two["streams"]["video"]["duration"])
        wrong = [] if two["unique"] == two["frames"] and abs(two["frames"] - length * 60) < 1 and two["steps"] == 1 else [f"{two['frames']} frames, {two['unique']} times, {two['steps']} steps"]
        self.pair.note("frame times", "; ".join(wrong + ([f"streams end {two['gap']:.3f} s apart"] if two["gap"] > .05 else [])) or None, label)
        self.pair.note("sound", None if sums["a"] == others["a"] else "the sound differs", label)
        same = self.pictures(a, b, sums["v"] == others["v"], label)
        self.rows.append({"case": label, "pictures": same, "frames": two["frames"], "endGap": round(two["gap"], 4), "seconds": seconds})


    def pictures(self, a, b, equal, label):
        given = {name: recorded(self.pair.work / name) for name in self.pair.sides}
        same = "identical" if equal else psnr(a, b)
        if given["python"] or given["native"]:
            self.pair.note("given to FFmpeg", compare(given["python"], given["native"]), label)
            return f"{same}, FFmpeg given the same"
        self.pair.note("pictures", None if same == "identical" or same > 38 else f"lowest PSNR {same}", label)
        return same


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("projects", nargs="+", type=Path)
    for name in ("app", "tool", "work"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    parser.add_argument("--only", default="")
    parser.add_argument("--python", action="store_true")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    options.work.mkdir(parents=True, exist_ok=True)
    if any(options.work.iterdir()):
        raise SystemExit("The work folder must be empty.")
    work = Path(os.path.realpath(options.work))
    for number, source in enumerate(options.projects):
        for name in ("python", "native"):
            shutil.copytree(source, work / name / f"song-{number}")
    (work / "native/tmp").mkdir()
    # The app's renderer, behind a switch that makes it fail.
    failing, renderer = work / "failing", work / "renderer"
    renderer.write_text(f"#!/bin/sh\nmode=$(cat '{failing}' 2>/dev/null)\ncase \"$mode:$*\" in\n  *--probe-json*) ;;\n  all:*) echo 'The test stopped this renderer.' >&2; exit 9;;\n"
                        f"  encoder:*'--output -') ;;\n  encoder:*) echo 'The test has no hardware encoder.' >&2; exit 9;;\nesac\nexec '{(options.app / 'Contents/MacOS/protokerender').resolve()}' \"$@\"\n")
    recorder = work / "ffmpeg"
    recorder.write_text(RECORDER.format(python=sys.executable, ffmpeg=FFMPEG))
    for program in (renderer, recorder):
        program.chmod(0o755)
    tool = options.tool.resolve()
    python = Python(options.app.resolve(), work / "python", PROTOKE_DIRECTOR_CLI="" if options.python else tool, PROTOKE_RENDER_CLI=renderer, LYRIC_VIDEO_FFMPEG=recorder)
    native = Native(tool, {**python.service.environment, "PROTOKE_DIRECTOR_CLI": str(tool), "PROTOKE_RENDER_CLI": str(renderer)}, work / "native")
    pair = Pair({"python": python, "native": native}, work)
    chosen = [name for name in options.only.split(",") if name] or [*CASES, "conflicts", "clip", "stop"]
    rows = []
    try:
        if len(options.projects) > 1:
            batch(pair, work, len(options.projects), rows)
        for number in range(len(options.projects) if chosen != ["batch"] else 0):
            song = f"song-{number}"
            exports = Exports(pair, song, f"@/{song}/Protoke.project.json")
            rows.append(exports.rows)
            for name in chosen:
                if name in CASES:
                    look, chosen_renderer = CASES[name]
                    if look.get("director") and not exports.prepared["music"].get("structure"):
                        continue
                    failing.write_text(FAILING.get(name, ""))
                    if exports.open({**PLAIN, **look}):
                        # A last change arrives with the export itself.
                        state, seconds = exports.render(name, renderer=chosen_renderer, accent="#2288cc", active="#f0e020")
                        refused = name in ("native-refused", "director-compatible", "renderer-fails-native")
                        pair.note("outcome", None if state["status"] == ("failed" if refused else "done") else f"{state['status']} {state['errors']}", name)
                        exports.files(name, seconds)
                    exports.close()
                    failing.write_text("")
                else:
                    globals()[name](exports)
    finally:
        python.close()
        native.close()
    if native.alarm.is_file():
        pair.failures.append("Python was started: " + native.alarm.read_text()[:400])
    for label, row in pair.count.items():
        print(("ok   " if not row["different"] else "FAIL ") + f"{label}: {row['compared'] - row['different']} of {row['compared']}")
    for row in (row for song in rows for row in song):
        print(f"     {row['case']}: pictures {row['pictures']}, {row['frames']} frames, ends {1000 * row['endGap']:.0f} ms apart, {row['seconds'].get('python')} s Python, {row['seconds'].get('native')} s native")
    print(*(f[:900] for f in pair.failures[:14]), sep="\n")
    if options.output:
        options.output.write_text(json.dumps({"compared": pair.count, "exports": rows, "failures": pair.failures}, indent=1, ensure_ascii=False) + "\n")
    return bool(pair.failures)


def batch(pair, work, count, rows):
    """Every song of a queue at once, each with a look of its own, and one last change to the song on screen."""
    looks = ({"compositionMode": "artwork", "lineCount": 1, "accent": "#ff8800"}, {"compositionMode": "protogen", **FACE, "faceVisor": "curved", "accent": "#22ccff"})
    exports = []
    for number in range(count):
        song = Exports(pair, f"song-{number}", f"@/song-{number}/Protoke.project.json")
        for folder in song.folders.values():
            for path in (folder / "Protoke.project.json", *folder.glob("*.visual.json")):
                data = json.loads(path.read_bytes())
                data["settings"].update({**PLAIN, "director": False, **looks[number % 2]})
                path.write_text(json.dumps(data, ensure_ascii=False))
        exports.append(song)
    jobs, states = {}, {}
    for name, side in pair.sides.items():
        jobs[name] = side.ask("studio/prepare", {"tracks": [{"project": str(work / name / f"song-{n}/Protoke.project.json")} for n in range(count)], "recognise": True,
                                                          "interruptible": True, "format": "landscape"})[1]["jobId"]
        waited(side, jobs[name])
        side.ask("studio/render", {"jobId": jobs[name], "track": 1, "font": "Georgia"})
        states[name] = pair.clean(name, {k: v for k, v in waited(side, jobs[name]).items() if k not in ("id", "log", "items")})
    pair.note("batch ending", compare(states["python"], states["native"]) or (None if len(states["native"]["results"]) == count else str(states["native"])[:400]))
    for song in exports:
        song.files(f"batch {song.song}", {})
        rows.append(song.rows)


def conflicts(exports):
    """A file of that name is there already: refuse, skip, number the new one, and replace."""
    pair, name = exports.pair, None
    for policy in ("protect", "skip", "keep", "keep", "replace", "nonsense"):
        if not exports.open():
            return
        name = name or Path(pair.sides["native"].ask(f"studio/{pair.jobs[exports.song]['native']}/0/track")[1]["summary"]["output"]).name
        for folder in exports.folders.values():
            if not (folder / name).exists():
                (folder / name).write_bytes(b"someone's own file")
        exports.render(f"conflict {policy}", renderer="automatic", outputs={"0": policy}, director=False, compositionMode="artwork")
        states = {n: {p.name: p.read_bytes() == b"someone's own file" for p in folder.iterdir() if p.suffix == ".mp4"} for n, folder in exports.folders.items()}
        pair.note("conflict files", compare(states["python"], states["native"]) or (None if states["native"][name] == (policy != "replace") or policy == "nonsense" else f"{policy}: {states['native']}"), policy)
        exports.close()
    for folder in exports.folders.values():
        for path in folder.glob("*"):
            if path.name not in exports.before["python"]:
                path.unlink()


def clip(exports):
    pair = exports.pair
    for look in ({**FLAT, **FACE, "visualMode": "party", "partyEffect": "roll", "waveform": "center"}, {**FLAT, "face": False, "visualMode": "ambient", "waveform": "off", "lineCount": 3}):
        if not exports.open(look):
            return
        for position in (0, exports.prepared["song"]["duration"] / 2, exports.prepared["song"]["duration"]):
            pair.ask("studio/clip", {"track": 0, "position": position, "renderer": "compatibility", "lineCount": look.get("lineCount", 2)}, exports.song)
            made = {"python": next((pair.work / "python/tmp").rglob("preview.mp4"), None),
                    "native": pair.sides["native"]._ask({"media": [pair.jobs[exports.song]["native"], 0, "preview"]})[1]}
            if not all(made.values()):
                pair.note("clip video", str(made))
                continue
            (one, sums), (two, others) = facts(made["python"]), facts(made["native"])
            same = exports.pictures(made["python"], made["native"], sums == others, f"clip {position}")
            pair.note("clip video", compare(one, two), str(position))
            print(f"     clip at {position:.1f} s: pictures {same}")
        exports.close()


def stop(exports):
    """Stopping leaves no video and no working folder, and the song can be exported afterwards."""
    pair = exports.pair
    for renderer in ("native", "compatibility"):
        if not exports.open({**PLAIN, "director": False, "compositionMode": "artwork"}):
            return
        for name, side in pair.sides.items():
            job = pair.jobs[exports.song][name]
            side.ask("studio/render", {"jobId": job, "track": 0, "renderer": renderer, "director": False, "compositionMode": "artwork"})
            waited(side, job, lambda state: state["stage"] == "rendering" and state["progress"] > .42)
            started = time.perf_counter()
            side.ask("studio/cancel", {"jobId": job})
            state = waited(side, job)
            pair.seconds[name].setdefault(f"stop {renderer}", []).append(time.perf_counter() - started)
            left = [p.name for p in exports.folders[name].glob("*.mp4")] + tidy(exports.folders[name])
            pair.note(f"stopped ({name})", None if state["status"] == "cancelled" and state["review"][0]["state"] == "ready" and not left else f"{state['status']} {state['review'][0].get('state')} {left}", renderer)
        _, seconds = exports.render(f"after stopping {renderer}", renderer=renderer)
        exports.files(f"after stopping {renderer}", seconds)
        exports.close()
    print("     stopping:", {name: {k: round(v[0], 2) for k, v in rows.items() if k.startswith("stop")} for name, rows in pair.seconds.items()})


if __name__ == "__main__":
    sys.exit(main())
