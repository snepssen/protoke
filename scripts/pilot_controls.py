"""E24's independence control, run on the helper inside the packaged app.

Acoustic evidence must not depend on what the words are said to be. The same
recording is analysed with its words, with none, and with unrelated ones.

    python scripts/pilot_controls.py Protoke.app MIX LEAD WORDS.json OUTPUT_FOLDER
"""
import json
from pathlib import Path
import shutil
import subprocess
import sys

app, mix, lead, words, out = map(Path, sys.argv[1:6])
MODELS = Path.home() / "Library/Caches/protoke/acoustic-pilot-e24"
OTHER = ("zebra", "quick", "lamp", "mouth")


def run(name, priors):
    source, target = out / f"{name}-words.json", out / f"{name}.json"
    source.write_text(json.dumps(priors))
    subprocess.run([app / "Contents/MacOS/protokepilot", mix, target, "--weights", MODELS / "e9-e10.json",
                    "--ownership", MODELS / "ownership.json", "--words", source, "--espeak", shutil.which("espeak-ng"),
                    "--voice", lead], check=True, capture_output=True)
    return json.loads(target.read_text())


given = json.loads(words.read_text())
swapped = [dict(w, text=OTHER[i % 4]) for i, w in enumerate(given)]
results = {"given": run("given", given), "none": run("none", []),
           "unrelated": run("unrelated", [dict(w, recognised=None, supplied=None) for w in swapped]),
           "unrelated lyrics, words heard": run("lyrics", [dict(w, recognised=g["text"], supplied=w["text"])
                                                           for w, g in zip(swapped, given)])}
base = results["given"]
summary = {name: dict(sameEvidence=all(value["analysis"][k] == base["analysis"][k] for k in ("events", "trajectory")),
                      occurrences=value["projection"]["occurrenceCount"], dividedWords=len(value["projection"]["words"]),
                      words=len(given) if name != "none" else 0) for name, value in results.items()}
(out / "independence.json").write_text(json.dumps(summary, indent=1))
print(json.dumps(summary, indent=1))
