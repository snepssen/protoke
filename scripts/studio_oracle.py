"""Compare the native studio backend with the Python service, operation by operation.

Both answer the same requests with a private home folder of their own, seeded
with copies of the given face presets and export statistics, so nothing of the
person's is changed. Numbers must be equal, not close; files that both write
must be the same bytes.

    python scripts/studio_oracle.py Protoke.app --work FOLDER [--config FOLDER] [--output REPORT.json]
"""
import argparse
from http.client import RemoteDisconnected
import json
import os
from pathlib import Path
import random
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).parents[1]))
sys.path.insert(0, str(Path(__file__).parent))
import face_presets  # noqa: E402
import packaged_health  # noqa: E402
import render_usage  # noqa: E402

CONFIG = "Library/Application Support/protoke"
#: A path, a time or an identifier of the run, which cannot be the same.
OWN = {"snapshot", "time", "reportJSON", "summary"}


class Native:
    """`protoke studio`, with the environment the packaged service gets."""

    def __init__(self, app, service, folder):
        self.tool, self.folder = app / "Contents/MacOS/protoke", folder
        self.environment = {**service.environment, "HOME": str(folder), "PROTOKE_BACKEND": str(Path(__file__).parents[1]), "PROTOKE_PYTHON": sys.executable}

    def call(self, path, body=None):
        command = [str(self.tool), "studio", f"api/{path}", *(["-"] if body is not None else [])]
        done = subprocess.run(command, input=json.dumps(body) if body is not None else None, env=self.environment,
                              capture_output=True, text=True, timeout=120)
        try:
            answer = json.loads(done.stdout)
        except ValueError:
            raise RuntimeError(f"{path}: {done.returncode} {done.stderr[-400:]}") from None
        return done.returncode, answer


def ask(service, path, body=None):
    try:
        return 0, service.call(path, body)
    except HTTPError as error:
        return 1, json.load(error)
    except RemoteDisconnected:
        return 1, None          # the handler itself failed


def same(python, native, home):
    """The first difference, or None. Folders below the two private homes count as equal."""
    def plain(value):
        if isinstance(value, dict):
            return {key: plain(item) for key, item in value.items() if key not in OWN}
        if isinstance(value, list):
            return [plain(item) for item in value]
        if isinstance(value, str):
            for folder in home:
                value = value.replace(os.path.realpath(folder), "HOME").replace(str(folder), "HOME")
            return value
        return value

    def walk(a, b, at):
        if isinstance(a, dict) and isinstance(b, dict):
            if a.keys() != b.keys():
                return f"{at}: keys {sorted(a.keys() ^ b.keys())}"
            return next((found for key in a if (found := walk(a[key], b[key], f"{at}.{key}"))), None)
        if isinstance(a, list) and isinstance(b, list):
            if len(a) != len(b):
                return f"{at}: {len(a)} against {len(b)} items"
            return next((found for i, pair in enumerate(zip(a, b)) if (found := walk(*pair, f"{at}[{i}]"))), None)
        return None if a == b and isinstance(a, bool) == isinstance(b, bool) else f"{at}: {a!r} against {b!r}"

    python, native = intended(plain(python)), intended(plain(native))
    return walk(python, native, "answer")


def intended(answer):
    """An answer without what differs on purpose: only the native side separates a voice by itself."""
    if isinstance(answer, dict):
        if isinstance(rows := answer.get("separators"), list):
            answer = {**answer, "separators": [row for row in rows if row.get("name") != "protoke"]}
        if isinstance(answer.get("separation"), dict):
            answer = {key: value for key, value in answer.items() if key != "separation"}
    return answer


def dials(rng):
    def group(ranges, wide):
        return {key: rng.uniform(low - wide, high + wide) for key, (low, high) in ranges.items() if rng.random() < .9}
    wide = rng.choice([0, 0, .5])
    return {"eye": group(face_presets.EYE_DIALS, wide), "mouth": group(face_presets.MOUTH_DIALS, wide), **group(face_presets.FACE_DIALS, wide)}


def cases(saved):
    rng = random.Random(34)
    for name in ("defaults", "stats", "analysis-capabilities", "render-capabilities"):
        yield name, None
    yield "studio/component-status", {}
    yield "studio/acoustic-cache", {}
    yield "face/presets", {}
    for kind, path in (("audioFolder", "FOLDER"), ("audio", "FOLDER"), ("folder", "FOLDER"), ("audio", "FOLDER/Song.wav"), ("audio", " /not/there "),
                       ("audioFolder", "FOLDER/empty"), ("audioFolder", "FOLDER/Song.wav"), ("audio", "")):
        yield "expand", {"kind": kind, "path": path}
    yield "assets", {"files": ["FOLDER/Song.wav", "FOLDER/below/Other.mp3", "/not/there.wav"]}
    # Every built-in and saved face in both styles, then random ones.
    for entry in saved:
        for style, columns in (("solid", 36), ("matrix", 36)):
            yield "face/preview", {"dials": entry["dials"], "style": style, "columns": columns, "motion": 1}
    for index in range(80):
        yield "face/preview", {"dials": dials(rng), "style": rng.choice(["solid", "matrix"]),
                               "columns": rng.choice([12, 24, 36, 48, 64]), "motion": rng.choice([0, .5, 1, 1.7, 2])}
    yield "face/preview", {}
    yield "face/preview", {"dials": {"eye": {"openness": "wide"}, "motion": None}}
    for index in range(12):
        yield "face/save", {"name": f"  Néw face {index} ✨ ", "dials": dials(rng)}
    yield "face/save", {"name": "e\u0301" * 60, "dials": {}}
    yield "face/save", {"name": "Quote \" back\\slash \t tab \U0001f600", "dials": {"sharpness": 1}}
    for name in ("", "   ", "smug", "visor"):
        yield "face/save", {"name": name, "dials": {}}
    yield "face/delete", {"name": "Néw face 3 ✨"}
    yield "face/delete", {"name": "not there"}
    yield "face/presets", {}
    look = "LOOK"
    for body in ({}, {"name": ""}, {"name": "x" * 49, "look": look}, {"name": "Stage", "look": "none"}, {"name": " Stage ", "look": look},
                 {"name": "stage", "look": look}, {"name": "Émile", "look": look}, {"name": "zebra", "look": look}):
        yield "stats/preset", body
    yield "stats", None
    for action in ("setup", "check", "stop", "remove"):
        yield f"studio/component-{action}", {"component": "speech"} if action in ("setup", "remove") else {"component": "nothing"}
    yield "studio/component-remove", {"component": "acoustic", "confirmed": True}
    yield "studio/acoustic-cache", {"clear": True}


def statistics(path):
    """A small database with the person's kinds of rows, when none is given."""
    store = render_usage.Store(path)
    base = {"visualMode": "party", "partyEffect": "shuffle", "accent": "#FFD400"}
    for index in range(14):
        store.record({**base, "partyEffect": ["shuffle", "strobe", "waves"][index % 3], "lineCount": index % 4}, ["zoom", "strobe"][:index % 3])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--config", type=Path, help="copy face-presets.json and render-usage.sqlite3 from here")
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    failures, compared = [], {}
    with tempfile.TemporaryDirectory(dir=options.work, prefix="studio-") as work:
        homes = [Path(work) / name for name in ("python", "native")]
        for home in homes:
            (home / CONFIG).mkdir(parents=True)
            for name in ("face-presets.json", "render-usage.sqlite3"):
                if options.config and (options.config / name).is_file():
                    shutil.copy2(options.config / name, home / CONFIG / name)
            evidence = home / "Library/Caches/protoke/musical"
            for name in ("decoded", "events", "separate"):
                (evidence / name / "deep").mkdir(parents=True)
                (evidence / name / "deep/part").write_bytes(b"x" * 1234)
        if not (homes[0] / CONFIG / "render-usage.sqlite3").is_file():
            statistics(homes[0] / CONFIG / "render-usage.sqlite3")
            shutil.copy2(homes[0] / CONFIG / "render-usage.sqlite3", homes[1] / CONFIG)
        songs = Path(work) / "songs"
        (songs / "empty").mkdir(parents=True)
        (songs / "below").mkdir()
        for name in ("Song.wav", "Song.txt", "Song.png", "song.jpg", "Song (Vocals).wav", "below/Other.mp3", "below/.hidden.wav"):
            (songs / name).write_bytes(b"x")
        service = packaged_health.Service(options.app.resolve(), homes[0])
        try:
            native = Native(options.app.resolve(), service, homes[1])
            saved = service.call("face/presets", {})["presets"]
            looks = [row["id"] for row in service.call("stats")["popular"]]
            for path, body in cases(saved):
                if body and body.get("look") == "LOOK":
                    body = {**body, "look": looks[0] if looks else "none"}
                body = json.loads(json.dumps(body).replace("FOLDER", str(songs)))
                theirs, ours = ask(service, path, body), native.call(path, body)
                wrong = f"status {theirs} against {ours}"[:600] if theirs[0] != ours[0] else theirs[1] and same(theirs[1], ours[1], homes)
                row = compared.setdefault(path, {"compared": 0, "different": 0})
                row["compared"] += 1
                if theirs[1] is None:
                    print(f"note {path}: the Python handler fails on {json.dumps(body)[:120]}")
                if wrong:
                    row["different"] += 1
                    failures.append(f"{path} {json.dumps(body)[:160]}: {wrong}")
            files = [(home / CONFIG / "face-presets.json").read_bytes() for home in homes]
            compared["face-presets.json"] = {"compared": 1, "different": int(files[0] != files[1])}
            if files[0] != files[1]:
                failures.append("face-presets.json is written differently")
            dumps = [list(sqlite3.connect(home / CONFIG / "render-usage.sqlite3").iterdump()) for home in homes]
            compared["render-usage.sqlite3"] = {"compared": 1, "different": int(dumps[0] != dumps[1])}
            if dumps[0] != dumps[1]:
                failures.append("render-usage.sqlite3 differs")
        finally:
            service.close()
    for path, row in compared.items():
        print(("ok   " if not row["different"] else "FAIL ") + f"{path}: {row['compared'] - row['different']} of {row['compared']}")
    print(*failures[:25], sep="\n")
    if options.output:
        options.output.write_text(json.dumps({"compared": compared, "failures": failures}, indent=1, ensure_ascii=False) + "\n")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
