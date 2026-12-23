"""Projects saved before the prepared-song document, opened by the app and by the Python service.

Each side gets its own copy, caches and home folder. The words, their timing, the look, the
director's plan and the files of the saved project must come out the same, and the app must not
recognise a song again that was saved with its words.

    python scripts/older_projects.py Protoke.app --work FOLDER PROJECT_FOLDER...
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).parent))
import packaged_health  # noqa: E402


def finish(service, job):
    import time
    while (state := service.call(f"status/{job}"))["status"] == "running":
        time.sleep(.1)
    return state


def opened(kind, app, project, folder):
    folder.mkdir()
    shutil.copytree(project, folder / "project")
    before = {p.relative_to(folder): p.read_bytes() for p in (folder / "project").rglob("*") if p.is_file()}
    service = kind(app, folder)
    try:
        file = folder / "project/Protoke.project.json"
        job = service.call("studio/prepare", {"tracks": [{"project": str(file)}], "recognise": True, "interruptible": True, "reuseJson": True})["jobId"]
        state = finish(service, job)
        if state["status"] != "review":
            return {"status": state["status"], "errors": state["errors"]}
        track = service.call(f"studio/{job}/0/track")
        stages = {row["stage"]: row["status"] for row in track["summary"]["stages"]}
        service.call("studio/project-save", {"jobId": job, "track": 0, "destination": str(folder / "again")})
        changed = [str(p) for p, data in before.items() if not (folder / p).is_file() or (folder / p).read_bytes() != data]
        after = json.loads((folder / "again/Protoke.project.json").read_bytes())
        return {"status": "review", "words": [(w["text"], w["start"], w["end"]) for w in track["words"]], "settings": track["settings"],
                "stages": stages, "changed": changed, "seed": track["settings"].get("directorSeed"), "document": "prepared" in after or any("prepared" in name for name in after["assets"])}
    finally:
        service.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("projects", nargs="+", type=Path)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    options = parser.parse_args()
    app, failures, rows = options.app.resolve(), [], []
    with tempfile.TemporaryDirectory(dir=options.work, prefix="older-") as work:
        for number, project in enumerate(options.projects):
            place = Path(work) / str(number)
            place.mkdir()
            sides = {"python": packaged_health.Service, "native": packaged_health.Studio}
            with ThreadPoolExecutor(2) as pool:
                found = dict(zip(sides, pool.map(lambda side: opened(sides[side], app, project, place / side), sides)))
            python, native = found["python"], found["native"]
            wrong = [key for key in python.keys() | native.keys() if key not in ("stages", "changed", "document") and python.get(key) != native.get(key)]
            if "settings" in wrong and "settings" in native:
                wrong += [f"{k}: {python['settings'].get(k)!r} and {native['settings'].get(k)!r}" for k in python["settings"].keys() | native["settings"].keys() if python["settings"].get(k) != native["settings"].get(k)]
            saved = project / "Protoke.project.json"
            looks = json.loads(saved.read_bytes()).get("settings", {})
            if native.get("status") == "review":
                wrong += [f"the saved {k} was not kept" for k, v in looks.items() if k in native["settings"] and native["settings"][k] != v and python["settings"].get(k) == v]
                if not native["document"]:
                    wrong.append("the new project has no prepared song")
                if native["changed"] != python["changed"]:
                    wrong.append(f"files changed in the old project: {native['changed']} here, {python['changed']} by Python")
                if native["stages"].get("recognition") == "succeeded" and python["stages"].get("recognition") != "succeeded":
                    wrong.append("recognised again")
            rows.append({"project": project.name, "different": wrong, "native": native.get("stages") or native, "words": len(native.get("words", []))})
            print(("ok   " if not wrong else "FAIL ") + f"{project.name}: {native.get('status')}, {len(native.get('words', []))} words, {native.get('stages') or native}, changed {native.get('changed')}", *wrong, sep="\n       ", flush=True)
            failures += wrong
    if options.output:
        options.output.write_text(json.dumps(rows, indent=1, ensure_ascii=False) + "\n")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
