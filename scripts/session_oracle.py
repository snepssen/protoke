"""Edit prepared projects with the native studio and with the Python service, and compare every answer.

    python scripts/session_oracle.py --app Protoke.app --tool PROTOKE --work EMPTY_FOLDER [--edits N] [--seed N] [--python] PROJECT...

Each project is copied once for each side. Both open it, answer the same questions, take the same
edits (words, presentation, look, Auto Director, artwork, automation), and after each one the
answer must be equal, numbers exactly. Previews are compared by recipe and by their text files,
sidecars by their bytes. Then both save a new project, whose files are compared, and open it
again. The native side runs with Python forbidden, and the script fails if it starts a process
that is Python.
--python keeps the service from using the native planner and character, so that nothing is shared.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
import time
from urllib.error import HTTPError

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
import packaged_health  # noqa: E402


class Native:
    """`protoke studio --serve`: one session, with Python named by a program that only reports its use."""

    def __init__(self, tool, environment, folder):
        self.alarm = folder / "python-was-started"
        trap = folder / "trap"
        trap.mkdir()
        for name in ("python", "python3", "python3.13"):
            (trap / name).write_text(f"#!/bin/sh\necho \"$0 $@\" >> '{self.alarm}'\nexit 97\n")
            (trap / name).chmod(0o755)
        environment = {**environment, "HOME": str(folder), "TMPDIR": str(folder / "tmp"), "PROTOKE_PYTHON": str(trap / "python3"),
                       "PATH": f"{trap}:{environment['PATH']}"}
        self.errors = (folder / "native.log").open("w")
        self.process = subprocess.Popen([str(tool), "studio", "--serve"], env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errors, text=True)

    def _ask(self, request):
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError(f"The native session ended ({self.process.wait(10)}) at {json.dumps(request)[:200]}")
        answer = json.loads(line)
        return answer["code"], answer["answer"]

    def ask(self, path, body=None):
        return self._ask({"path": f"api/{path}", **({} if body is None else {"body": body})})

    def close(self):
        self.process.stdin.close()
        self.process.wait(20)
        self.errors.close()


class Python:
    def __init__(self, app, folder, **changes):
        (folder / "tmp").mkdir(exist_ok=True)
        self.service = packaged_health.Service(app, folder, TMPDIR=folder / "tmp", **changes)

    def ask(self, path, body=None):
        try:
            return 0, self.service.call(path, body)
        except HTTPError as error:
            return 1, json.load(error)

    def close(self):
        self.service.close()


def compare(a, b, at="answer", near=0.0):
    if isinstance(a, dict) and isinstance(b, dict):
        if a.keys() != b.keys():
            return f"{at}: keys {sorted(a.keys() ^ b.keys())}"
        return next((found for key in a if (found := compare(a[key], b[key], f"{at}.{key}", near))), None)
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            return f"{at}: {len(a)} against {len(b)} items"
        return next((found for i, pair in enumerate(zip(a, b)) if (found := compare(*pair, f"{at}[{i}]", near))), None)
    if near and type(a) is type(b) is float and abs(a - b) <= near:
        return None
    return None if a == b and isinstance(a, bool) == isinstance(b, bool) else f"{at}: {str(a)[:160]!r} against {str(b)[:160]!r}"


class Pair:
    def __init__(self, sides, work):
        self.sides, self.work, self.jobs = sides, work, {}
        self.near = 0.0         # how far numbers may be apart: only where each side measured the music itself
        self.count, self.failures, self.seconds = {}, [], {"python": {}, "native": {}}

    def clean(self, name, value):
        """The answer without what belongs to one run: its folders, its queue and the clock."""
        text = json.dumps(value, ensure_ascii=False)
        for root in {os.path.realpath(self.work / name), str(self.work / name)}:
            text = text.replace(root, "@")
        text = re.sub(r"\"(?:/private)?(?:@/tmp|/var/folders/[^\"]*?/T)/[^\"]*?([^\"/]*)\"", r'"TEMP/\1"', text)
        text = re.sub(r"@/tmp/[^\"]*?([^\"/]*)\"", r'TEMP/\1"', text)
        text = re.sub(r"@/Library/Caches/protoke/", "CACHE/", text)
        # Each side keeps what it makes from a picture in its own place, or still has it from the project.
        text = re.sub(r"(?:CACHE/artwork/[0-9a-f]{24}|@/song-\d+/Prepared)/(original|protected|safe-motion|subject|background|rim-\d)\.png", r"ARTWORK/\1.png", text)
        text = re.sub(r"\._cover_(\d+x\d+)_\w+\.png", r"cover-\1.png", text)
        text = re.sub(r"\[\d\d:\d\d:\d\d\] ", "", text)
        for jobs in self.jobs.values():
            if name in jobs:
                text = text.replace(jobs[name], "JOB")
        return json.loads(text)

    def note(self, label, found, detail=""):
        row = self.count.setdefault(label, {"compared": 0, "different": 0})
        row["compared"] += 1
        if found:
            row["different"] += 1
            self.failures.append(f"{label} {detail}: {found}")

    def ask(self, path, body=None, song=None, label=None, only=None):
        answers = {}
        for name, side in self.sides.items():
            def own(value):
                if isinstance(value, str):
                    return value.replace("@", str(self.work / name), 1) if value.startswith("@/") else value
                if isinstance(value, list):
                    return [own(v) for v in value]
                return {k: own(v) for k, v in value.items()} if isinstance(value, dict) else value
            job = self.jobs.get(song, {}).get(name, "")
            started = time.perf_counter()
            answers[name] = side.ask(path.replace("JOB", job), None if body is None else own({**body, **({"jobId": job} if job else {})}))
            label = label or path.split("/")[-1]
            self.seconds[name].setdefault(label, []).append(time.perf_counter() - started)
        codes = {name: answer[0] for name, answer in answers.items()}
        errors = [answer.get("error", "") if isinstance(answer, dict) else "" for _, answer in answers.values()]
        if all("File exists" in e for e in errors):          # each system's own words for it
            found = None
        elif codes["native"] == 3 or codes["python"] != codes["native"]:
            found = f"{answers['python'] if codes['python'] else 'answered'} against {answers['native'] if codes['native'] else 'answered'}"[:500]
        else:
            cleaned = {name: self.clean(name, only(answer[1]) if only and not codes[name] else answer[1]) for name, answer in answers.items()}
            found = compare(cleaned["python"], cleaned["native"], near=self.near)
        self.note(label, found, json.dumps(body, ensure_ascii=False)[:240])
        return answers

    def files(self, answers):
        """The text files of a preview."""
        texts = {}
        for name, (_, answer) in answers.items():
            named = {}
            for path in re.findall(r"\"(/[^\"]+\.(?:ass|json))\"", json.dumps(answer.get("composition"), ensure_ascii=False)):
                if Path(path).is_file():
                    named[Path(path).name] = Path(path).read_bytes()
            texts[name] = named
        a, b = texts["python"], texts["native"]
        self.note("preview files", f"{sorted(a)} against {sorted(b)}" if a.keys() != b.keys() else next((f"{n} differs" for n in a if a[n] != b[n]), None))

    def sidecars(self, folder, label):
        trees = {}
        for name in self.sides:
            root = self.work / name / folder
            trees[name] = {str(p.relative_to(root)): p for p in sorted(root.rglob("*")) if p.is_file() and not p.name.startswith("._")}
        a, b = trees["python"], trees["native"]
        found = f"files {sorted(a.keys() ^ b.keys())}" if a.keys() != b.keys() else None
        for name in a if not found else ():
            if a[name].read_bytes() == b[name].read_bytes() or name.startswith("Prepared/"):
                continue
            if name == "Protoke.project.json":
                one, two = (json.loads(p.read_bytes()) for p in (a[name], b[name]))
                for row in (one, two):
                    for key in ("id", "created", "projectId"):
                        row.pop(key, None)
                    row["assets"].get("prepared", {}).pop("sha256", None)
                    for asset in row["assets"].values():
                        if "Prepared/" in str(asset.get("path")):
                            asset.pop("sha256", None)
                            asset.pop("size", None)
                found = compare(one, two, name)
            else:
                found = f"{name} differs"
            if found:
                break
        self.note(label, found)
        return trees


def document(trees, pair, song):
    """Both saved documents must hold the same values."""
    import prepared_song
    from prepared_song_oracle import differences
    read = {}

    def placed(value, root):
        """The value with the project's own folder taken out of its paths."""
        if isinstance(value, str):
            return value.replace(root, "@")
        if isinstance(value, dict):
            return {key: placed(item, root) for key, item in value.items()}
        if isinstance(value, (list, tuple)):
            return type(value)(placed(item, root) for item in value)
        return placed(vars(value), root) if hasattr(value, "__dict__") else value

    for name, tree in trees.items():
        manifest = json.loads(tree["Protoke.project.json"].read_bytes())
        root = tree["Protoke.project.json"].parent
        assets = {key: str(root / row["path"]) for key, row in manifest["assets"].items()}
        if "prepared" not in assets:
            pair.note("saved document", "no document")
            return
        value = prepared_song.read(assets["prepared"], assets)
        read[name] = placed({k: v for k, v in value.items() if k != "folder"}, str(root))
    if pair.near:                               # music_oracle.py compares the measurements themselves
        for value in read.values():
            for source in (value["evidence"] or {"sources": {}})["sources"].values():
                source["features"] = {name: list(curve.shape) for name, curve in source["features"].items()}
                source["signature"] = ""
            # Fingerprints of what each side measured.
            for structure in (value.get("structure"), (value.get("_directionSnapshot") or {}).get("structure")):
                if structure:
                    structure["provenance"]["evidence"] = ""
            if value.get("_directionSnapshot"):
                value["_directionSnapshot"]["plan"]["inputs"]["analysisSHA256"] = ""
    found = differences(read["python"], read["native"])
    pair.note("saved document", "; ".join(found[:4]) or None, song)


def picture(path, seed):
    rng = random.Random(seed)
    base = [rng.randrange(256) for _ in range(6)]
    path.write_bytes(b"P6\n160 120\n255\n" + bytes(min(255, (base[c] * (160 - x) + base[c + 3] * x) // 160 if (x // 20 + y // 20) % 2 else base[c]) for y in range(120) for x in range(160) for c in range(3)))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("projects", nargs="+", type=Path)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--tool", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--edits", type=int, default=12)
    parser.add_argument("--seed", type=int, default=34)
    parser.add_argument("--python", action="store_true")
    parser.add_argument("--picture", type=Path, help="artwork to change to, beside a made-up one")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    options.work.mkdir(parents=True, exist_ok=True)
    if any(options.work.iterdir()):
        raise SystemExit("The work folder must be empty.")
    work = Path(os.path.realpath(options.work))
    projects = []
    for number, source in enumerate(options.projects):
        for name in ("python", "native"):
            shutil.copytree(source, work / name / f"song-{number}")
            picture(work / name / f"cover-{number}.ppm", number)
        projects.append(f"song-{number}")
    if options.picture:
        for name in ("python", "native"):
            shutil.copyfile(options.picture, work / name / ("picture" + options.picture.suffix))
    (work / "native/tmp").mkdir()
    helper = {"PROTOKE_DIRECTOR_CLI": "" if options.python else options.tool.resolve()}
    python = Python(options.app.resolve(), work / "python", **helper)
    native = Native(options.tool.resolve(), {**python.service.environment, "PROTOKE_DIRECTOR_CLI": str(options.tool.resolve())}, work / "native")
    pair = Pair({"python": python, "native": native}, work)
    import app
    from composition_parity import looks
    rng = random.Random(options.seed)
    try:
        for number, song in enumerate(projects):
            edit(pair, app, looks, rng, options, number, song)
    finally:
        python.close()
        native.close()
    if native.alarm.is_file():
        pair.failures.append("Python was started: " + native.alarm.read_text()[:400])
    for label, row in pair.count.items():
        times = [round(1000 * sum(pair.seconds[n].get(label, [0])) / max(1, len(pair.seconds[n].get(label, [0])))) for n in ("python", "native")]
        print(("ok   " if not row["different"] else "FAIL ") + f"{label}: {row['compared'] - row['different']} of {row['compared']}  ({times[0]} ms Python, {times[1]} ms native)")
    print(*(f[:700] for f in pair.failures[:14]), sep="\n")
    if options.output:
        means = {n: {k: round(sum(v) / len(v), 4) for k, v in s.items()} for n, s in pair.seconds.items()}
        options.output.write_text(json.dumps({"compared": pair.count, "seconds": means, "failures": pair.failures}, indent=1, ensure_ascii=False) + "\n")
    return bool(pair.failures)


def opened(pair, song, manifest, recognise, **more):
    answers = pair.ask("studio/prepare", {"tracks": [{"project": manifest}], "recognise": recognise, "interruptible": True, "format": "landscape", **more}, label="prepare", only=lambda a: sorted(a))
    if any(code for code, _ in answers.values()):
        return None
    pair.jobs[song] = {name: answer["jobId"] for name, (_, answer) in answers.items()}
    started, states = time.perf_counter(), {}
    for name, side in pair.sides.items():
        while (state := side.ask(f"status/{pair.jobs[song][name]}")[1])["status"] == "running":
            time.sleep(.01)
            if time.perf_counter() - started > 240:
                raise SystemExit("Opening took too long.")
        states[name] = state
        pair.seconds[name].setdefault("opened", []).append(time.perf_counter() - started)
        started = time.perf_counter()
    cleaned = {name: pair.clean(name, {k: v for k, v in s.items() if k not in ("id", "log", "items")}) for name, s in states.items()}
    pair.note("opened", compare(cleaned["python"], cleaned["native"]) or (None if states["native"]["status"] == "review" else f"{states['native']['status']} {states['native']['errors']}"), manifest)
    return states["python"]["status"] == states["native"]["status"] == "review"


def edit(pair, app, looks, rng, options, number, song):
    manifest = f"@/{song}/Protoke.project.json"
    settings = json.loads((pair.work / "python" / song / "Protoke.project.json").read_bytes())["settings"]
    prepared = json.loads(next((pair.work / "python" / song / "Prepared").glob("Song.json")).read_bytes())
    recognise = not prepared["analysis"]["lyricFree"]
    pair.near = 0.0 if prepared["music"].get("evidence") else 2e-5
    if not opened(pair, song, manifest, recognise):
        return
    studio = lambda action, label=None, only=None, **body: pair.ask(f"studio/{action}", {"track": 0, **body}, song, label, only)  # noqa: E731
    track = pair.ask("studio/JOB/0/track", None, song, "track")["python"][1]
    pair.ask("studio/JOB/3/track", None, song, "track")
    words, duration = track.get("words") or [], prepared["song"]["duration"]
    # Timing: every rule that refuses a word, then real corrections.
    studio("word", word=0, start=0, end=0)
    studio("word", word=len(words) + 5, start=1, end=2)
    for index in rng.sample(range(len(words)), min(5, len(words))):
        answer = studio("word-focus", word=index)["python"]
        if answer[0]:
            continue
        focus = answer[1]["focus"]
        low, high = focus["low"], focus["high"]
        choice = rng.random()
        if choice < .25:
            studio("word", word=index, leaveUntimed=True, revisit=True)
        else:
            start = low + (high - low) * rng.uniform(0, .3)
            studio("word", word=index, start=round(start, 3), end=round(high - (high - low) * rng.uniform(0, .3), 3), revisit=True, keepSelection=choice < .6)
        studio("gpu-preview", position=0, label="preview word", only=lambda a: a, word=index, start=low, end=high, revisit=True)
    for mode in ("phrase", "word", "syllable", "progressive", "adaptive", "none"):
        studio("presentation", mode=mode)
    for mode in ("sound", "adaptive", "word", "syllable", "none"):
        studio("pilot-presentation", mode=mode)
    for source in ("observation", "performance", "none"):
        studio("timing-source", source=source)
    # Looks, as someone editing would choose them.
    base = app.normalise_settings({**app.DEFAULTS, **settings, "face": bool(settings.get("face"))})
    for change, current in list(looks(rng, app, base, options.edits))[1:]:
        answers = studio("gpu-preview", position=round(rng.uniform(0, duration), 2), renderer="automatic", **change)
        if answers["native"][0] == 0 == answers["python"][0] and "composition" in answers["native"][1]:
            pair.files(answers)
    studio("gpu-preview", position=duration + 5)
    studio("gpu-preview", position=0, renderer="compatibility")
    studio("look", lineCount=1, accent="#12ab34")
    if prepared["music"].get("structure") and prepared["music"].get("evidence"):
        for body in ({"applyProfile": "cinematic", "compositionMode": "hybrid", "directorSeed": 5}, {"applyProfile": "precision"}, {"applyProfile": "party", "directorSeed": 991},
                     {"directorReducedMotion": True}, {"directorIntensity": "low", "directorLocks": ["palette"]}):
            studio("director", **body)
        studio("director", "regenerate", only=lambda a: sorted(a["settings"]), regenerate=True)
        studio("director", directorSeed=77)
    if prepared["music"].get("evidence"):
        for name in ("electronic", "winter", "off", "nothing"):
            studio("automation-switch", preset=name)
            studio("automation-defaults")
        route = {"source": "vocals", "feature": "intensity", "layer": "image", "parameter": "scale", "amount": .4, "attack": .1}
        for row in (route, {**route, "feature": "event:transient", "source": "drums", "hold": .2}, {**route, "feature": "nothing"}, {}):
            studio("automation-curve", route=row)
        studio("automation", automationRoutes=[route, {**route, "layer": "text", "parameter": "glow", "priority": 2}], automationIntensity=1.2)
        studio("automation-preset", name=f"Routes {number}")
        studio("automation-save", automationRoutes=[route])
    else:
        studio("automation", automationRoutes=[])
        studio("automation-switch", preset="winter")
    studio("automation-state")
    # Artwork: new pictures, which both sides analyse, then none, then the project's own.
    for cover in (f"@/cover-{number}.ppm", *(["@/picture" + options.picture.suffix] if options.picture else [])):
        studio("artwork", "new artwork", cover=cover)
        for mode in ("artwork", "hybrid"):
            studio("gpu-preview", "preview new artwork", position=1, compositionMode=mode)
    studio("artwork", cover=None)
    studio("gpu-preview", position=1)
    studio("artwork", cover="@/not/there.png")
    original = json.loads((pair.work / "python" / song / "Protoke.project.json").read_bytes())["assets"].get("cover")
    if original and rng.random() < .5:          # back to the picture that was analysed
        studio("artwork", cover=f"@/{song}/{original['path']}")
        studio("gpu-preview", position=1)
    if prepared["music"].get("structure") and prepared["music"].get("evidence"):
        studio("director", director=False)
    pair.ask("studio/JOB/0/track", None, song, "track")
    pair.sidecars(song, "sidecars")
    saved = f"{song} – Zapisany"
    studio("project-save", destination="")
    if all(not answer[0] for answer in studio("project-save", destination=f"@/{saved}", fontSizeIgnored=1, lineCount=2, accent="#445566").values()):
        document(pair.sidecars(saved, "saved project"), pair, song)
    studio("project-save", destination=f"@/{saved}")
    pair.ask("studio/discard", {}, song)
    pair.jobs.pop(song)
    # The new project opens as it was left.
    if opened(pair, song, f"@/{saved}/Protoke.project.json", recognise):
        pair.ask("studio/JOB/0/track", None, song, "track again")
        answers = studio("gpu-preview", "preview again", position=2)
        if not answers["native"][0] and not answers["python"][0]:
            pair.files(answers)
        pair.ask("studio/discard", {}, song)


if __name__ == "__main__":
    sys.exit(main())
