"""Compare native project saving and relinking with the Python reference.

    PROTOKE_RESEARCH=RESEARCH python scripts/project_save_oracle.py --tool PATH/TO/protoke --work EMPTY_DIR [--count 300]

Every case is saved twice, by `portable_project.create_here` and by `protoke project
create`. The folders must be the same: names, bytes, permissions and shared files. The
same goes for relinking. Songs are made up here, and with PROTOKE_RESEARCH the saved
projects in it are saved again too. Nothing outside the work folder is written.
"""
import argparse
import hashlib
import json
import os
import random
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import app
import native_project
import portable_project

NAMES = ["Song", "Żółć – live", "a.b.c", "CON", "com3", "COM0", "..dots.. ", "x" * 130, 'What? "Yes": <1|2>*', "ﬁ ß İ", "e\u0301te\u0301",
         "👩‍🎤 solo", " lead", "Lpt9", "tab\tname", "Song.words"]
NUMBERS = ["1", "0", "-0", "1.50", "1e5", "1E-7", "0.1", "-0.0", "12345678901234567890", "1.0", "2.5e+3", "1e400", "123456789012345680.0"]


def tree(folder):
    """Every file with its bytes, permissions and which others it shares storage with."""
    found, shared = {}, {}
    for path in sorted(folder.rglob("*")):
        name = str(path.relative_to(folder))
        info = path.lstat()
        if path.is_symlink():
            found[name] = ["link", os.readlink(path)]
            continue
        found[name] = [oct(info.st_mode), "" if path.is_dir() else hashlib.sha256(path.read_bytes()).hexdigest()]
        if path.is_file():
            shared.setdefault(info.st_ino, []).append(name)
    return found, sorted(names for names in shared.values() if len(names) > 1)


def outcome(call):
    try:
        return "saved", call()
    except Exception as exc:  # the reference's own failure is the expected answer
        return "refused", type(exc).__name__


def compare(work, name, prepared, settings, stems, packed, evidence):
    """None when both agree, else what differs."""
    direction = prepared.get("_directionSnapshot")
    results = []
    for side, save in (("python", portable_project.create_here), ("native", None)):
        folder = work / side
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir()
        target = folder / name
        if save:
            state, _ = outcome(lambda: save(target, prepared, settings, stems, packed=packed, include_evidence=evidence))
        else:
            state = "saved" if native_project.create(target, prepared, settings, stems, packed=packed,
                                                     include_evidence=evidence, direction=direction) else "refused"
        left = sorted(os.listdir(folder))
        results.append((state, left, tree(target) if state == "saved" else None))
    if results[0] == results[1]:
        return None, results[0][0]
    (state, left, one), (other, right, two) = results
    lines = [f"  {state} {left} / {other} {right}"]
    for file in sorted({**(one or [{}])[0], **(two or [{}])[0]}) if one and two else []:
        if one[0].get(file) != two[0].get(file):
            texts = [(work / side / name / file).read_text("utf-8", "replace")[:1500] if (work / side / name / file).is_file() else "-"
                     for side in ("python", "native")]
            at = next((i for i, (a, b) in enumerate(zip(*texts)) if a != b), 0)
            lines.append(f"  {file} {one[0].get(file, [0])[0]} {two[0].get(file, [0])[0]}: " + " / ".join(t[max(0, at - 40):at + 60] for t in texts))
    if one and two and one[1] != two[1]:
        lines.append(f"  shared {one[1]} / {two[1]}")
    return "\n".join(lines), results[0][0]


def song(rng, folder):
    """A made-up prepared song: files beside each other, some missing, some the same."""
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    pool = [rng.randbytes(rng.choice([0, 1, 40, 5000])) for _ in range(3)]

    def write(path, data=None):
        path.unlink(missing_ok=True)
        path.write_bytes(rng.choice(pool) if data is None else data)
        path.chmod(rng.choice([0o600, 0o644, 0o444]))
        return str(path)

    master = folder / (rng.choice(NAMES).replace("/", "_") + rng.choice([".wav", ".WAV", ".flac", ".mp3"]))
    prepared = {"audio": write(master)}
    if rng.random() < .3:
        link = folder / "link.wav"
        link.symlink_to(master)
        prepared["audio"] = str(link)
    for key, suffixes in (("cover", [".png", ".JPG"]), ("lyrics", [".txt", ".lrc", ".json", ".md"])):
        if rng.random() < .6:
            path = rng.choice([master.with_suffix(rng.choice(suffixes)), folder / ("other" + suffixes[0])])
            prepared[key] = write(path) if rng.random() < .9 else str(path)
            if key == "cover" and rng.random() < .4:
                write(path.with_suffix(".protect.png"))
    prepared["defaultCover"] = rng.random() < .2
    number = lambda: rng.choice(NUMBERS)
    timing = lambda: ('{"lines": [[{"text": "é \\u00e9 \\ud83d\\ude00", "start": %s, "end": %s}]], "report": %s, "b": {"x": [%s, null, true]}}' % (
        number(), number(), rng.choice(['"report.json"', "null", '""', json.dumps(str(folder / "report.json")), "false"]), number()))
    for suffix in portable_project.SIDECARS:
        if rng.random() < .5:
            text = timing() if rng.random() < .8 else rng.choice(["", "[1, 2]", "{bad", "null", "\ufeff{}", '{"a": 1, "a": 2}'])
            write(master.with_suffix(suffix), text.encode() if rng.random() < .95 else b"\xff\xfe{}")
    if rng.random() < .7:
        write(folder / "report.json")
    if rng.random() < .3:
        prepared["rawTranscript"] = write(folder / "raw.json")
    if rng.random() < .5:
        try:
            prepared["performance"] = json.loads(timing().replace("1e400", "7"))
        except ValueError:
            pass
    stems = []
    for index in range(rng.randrange(5)):
        path = folder / f"stem {index}{rng.choice(['.wav', '.FLAC'])}"
        if rng.random() < .85:
            write(path)
        row = {"id": rng.choice(["master", f"s-{index}", f"S_{index}", "vocals", "bad id" if rng.random() < .1 else f"x{index}"]),
               "role": rng.choice(["vocals", "drums", "backing-vocals"]), "path": str(path)}
        if rng.random() < .8:
            row.update(offsetUs=rng.choice([0, 0, 23_000, -5]), origin="supplied")
        stems.append(row)
    if stems and rng.random() < .6:
        prepared["companions"] = {"vocals": rng.choice(stems)["path"]}
    settings = {key: rng.choice([value, value, .1, None, "ü", [1, {"a": 1.5}]]) for key, value in app.DEFAULTS.items() if rng.random() < .8}
    settings.update(director=rng.random() < .5, outputDir="/private/place", cover="x")
    if rng.random() < .6:
        prepared["_directionSnapshot"] = {"plan": {"seed": 5, "scenes": [{"start": .25, "end": 1e-7}]}, "ü": None}
    return prepared, settings, stems


def relinks(rng, work, tool):
    """Moves files of a saved project and relinks them on both sides."""
    base = work / "relink"
    differences = []
    for index in range(80):
        shutil.rmtree(base, ignore_errors=True)
        prepared, settings, stems = song(rng, base / "source")
        packed = rng.random() < .5
        try:
            manifest = portable_project.create_here(base / "project", prepared, settings, [s for s in stems if s["id"] != "bad id"], packed=packed)
        except (OSError, ValueError, TypeError, AttributeError):
            continue
        document = json.loads(manifest.read_bytes())
        asset = rng.choice(["master", "master", *document["assets"], "nothing"])
        moved = base / "moved" / "New name.wav"
        moved.parent.mkdir()
        if asset in document["assets"]:
            where = portable_project.location(manifest, document["assets"][asset], document["mode"])
            if where.exists() and rng.random() < .9:
                shutil.copyfile(where, moved)
                if rng.random() < .7:
                    where.unlink()
                elif rng.random() < .5:
                    where.chmod(0o644)
                    where.write_bytes(b"conflict")
        if rng.random() < .1:
            moved.write_bytes(b"different")
        if rng.random() < .3:
            moved.with_suffix(".words.json").write_text("[]")
        if rng.random() < .3:
            manifest.write_text(json.dumps(document, indent=2).replace(": 1,", ": 1.0,"), encoding="utf-8")
        results = []
        keep = work / "relink.keep"
        shutil.rmtree(keep, ignore_errors=True)
        shutil.copytree(base, keep, symlinks=True)
        for native in (False, True):
            shutil.rmtree(base)
            shutil.copytree(keep, base, symlinks=True)
            if native:
                answer = subprocess.run([tool, "project", "relink", str(manifest), asset, str(moved)], capture_output=True)
                state = "ok" if answer.returncode == 0 else json.loads(answer.stdout)["error"]
            else:
                try:
                    portable_project.relink(manifest, asset, moved)
                    state = "ok"
                except ValueError as exc:
                    state = str(exc)
                except OSError:
                    state = "file error"
            results.append((state, tree(base)))
        same = results[0][1] == results[1][1] and (results[0][0] == results[1][0] or results[0][0] == "file error" != results[1][0] != "ok")
        if not same:
            differences.append((index, asset, packed, results[0][0], results[1][0],
                                [k for k in {**results[0][1][0], **results[1][1][0]} if results[0][1][0].get(k) != results[1][1][0].get(k)]))
    return differences


def real(work):
    """The saved projects of the research folder, saved again as the studio would."""
    root = os.environ.get("PROTOKE_RESEARCH")
    for manifest in sorted(Path(root).rglob(portable_project.MANIFEST)) if root else []:
        if work in manifest.parents or "fixtures" in manifest.parts:
            continue
        try:
            assets, settings, stems = portable_project.open_track(manifest)
        except (OSError, ValueError):
            continue
        direction = json.loads(Path(assets["direction"]).read_bytes()) if "direction" in assets else None
        yield manifest.parent.name, {"audio": assets["master"], "cover": assets.get("cover"), "lyrics": assets.get("lyrics"),
                                     "companions": {"vocals": assets.get("vocals")}, "_directionSnapshot": direction}, settings, stems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tool", required=True)
    parser.add_argument("--work", required=True, type=Path)
    parser.add_argument("--count", type=int, default=300)
    parser.add_argument("--seed", type=int, default=34)
    args = parser.parse_args()
    os.environ["PROTOKE_DIRECTOR_CLI"] = os.path.abspath(args.tool)
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    if any(work.iterdir()):
        parser.error("the work folder is not empty")
    rng = random.Random(args.seed)
    states, wrong = {}, []

    def check(name, *case):
        difference, state = compare(work, *case)
        states[state] = states.get(state, 0) + 1
        if difference:
            wrong.append(name)
            print(f"DIFFERENT {name}\n{difference}")

    for index in range(args.count):
        prepared, settings, stems = song(rng, work / "songs" / "Źródło")
        check(f"made-up {index}", rng.choice(["Project", "Mój projekt", "p.q"]), prepared, settings, stems, rng.random() < .7, rng.random() < .5)
    made = dict(states)
    found = 0
    for name, prepared, settings, stems in real(work):
        for packed in (True, False):
            found += 1
            check(f"{name} packed={packed}", "Copy", prepared, settings, stems, packed, True)
    differences = relinks(rng, work, os.environ["PROTOKE_DIRECTOR_CLI"])
    for row in differences:
        print("RELINK", row)
    print(json.dumps({"madeUp": made, "real": found, "different": len(wrong), "relinksDifferent": len(differences)}))
    return bool(wrong or differences)


if __name__ == "__main__":
    raise SystemExit(main())
