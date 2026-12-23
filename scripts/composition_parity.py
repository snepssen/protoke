"""Compare whole compositions built natively with the ones Python builds.

    python scripts/composition_parity.py --tool PROTOKE --app Protoke.app [--looks N] [--seed N] [--python] [--output OUT.json] FOLDER...

Each prepared song (Song.json) found in a FOLDER is copied with its media. It then goes through a
series of looks, one after another as someone editing would choose them: composition, Auto
Director, regenerate, character, lyrics, equaliser, automation and Party effects. For every look
the settings rules, the recipe, the lyric, face and equaliser tracks and the scene plan's key must
be equal. Without a FOLDER every kind of generated picture is drawn by both. Generated pictures are compared by their pixels; one step of 255 is allowed.
--python keeps the service from using the native planner and character, so that nothing is shared.
"""
import argparse
import json
import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]


def copied(document, work):
    """The document with its own copies of the media, so that nothing is written beside a song."""
    data, source = json.loads(document.read_bytes()), document.parent
    work.mkdir()
    for path in source.iterdir():
        if path.is_file() and path.name != "Song.json":
            shutil.copyfile(path, work / path.name)
    media = work / "media"
    media.mkdir()
    for key in ("master", "cover"):
        value = data["media"].get(key)
        if isinstance(value, dict) and "$path" in value:
            for path in (Path(value["$path"]), *([Path(value["$path"]).with_suffix(".protect.png")] if key == "cover" else [])):
                if path.is_file():
                    shutil.copyfile(path, media / path.name)
            old, new = value["$path"], str(media / Path(value["$path"]).name)
            # Its analysis names the picture too.
            data = json.loads(json.dumps(data, ensure_ascii=False).replace(json.dumps(old, ensure_ascii=False), json.dumps(new, ensure_ascii=False)))
    (work / "Song.json").write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    return work / "Song.json"


def looks(rng, app, base, count):
    """Settings a client could have on screen, each a few changes away from the last."""
    pick = lambda *values: rng.choice(values)  # noqa: E731
    colour = lambda: "#%06x" % rng.getrandbits(24)  # noqa: E731
    current = dict(base)
    yield {}, dict(current)
    for number in range(count):
        change = {}
        for kind in rng.sample(("composition", "director", "seed", "face", "visor", "place", "lyrics", "colours", "equaliser", "automation", "party", "still"), pick(1, 2, 3)):
            if kind == "composition":
                change.update(compositionMode=pick("auto", "artwork", "protogen", "hybrid", "legacy"), artworkFraming=pick("auto", "cover", "fit"), compositionSide=pick("auto", "left", "right"))
            elif kind == "director":
                change.update(director=True, directorIntensity=pick("low", "moderate", "high", "maximum"), directorCreativity=pick("low", "moderate", "high", "maximum"),
                              directorAesthetic=pick("simple", "elegant", "lovely", "wild"), directorPitch=pick("off", "subtle", "expressive"),
                              directorArtwork=pick("protect", "depth", "static"), directorProfile=pick("precision", "gentle", "cinematic", "electronic", "party"),
                              directorReducedMotion=rng.random() < .2, directorLocks=pick([], ["palette"], ["layout", "character"]),
                              directorGeneration=pick("classic", "e26", "e27"))
            elif kind == "seed":
                change.update(directorSeed=pick(0, rng.randrange(2 ** 31)))
            elif kind == "face":
                change.update(face=rng.random() < .7, faceStyle=pick("solid", "matrix"), faceExpression=pick("visor", "sharp", "happy"), faceColumns=pick(24, 36, 60),
                              faceBlink=pick(3.0, 5.0), faceMotion=pick(0.5, 1.0), faceVocals=rng.random() < .7, faceSound=rng.random() < .5)
            elif kind == "visor":
                change.update(faceVisor=pick("flat", "curved"), visorPerformance=pick("classic", "relaxed", "performer", "theatrical", "party"), visorSeed=rng.randrange(9999),
                              visorControls=pick({}, {"glow": .4, "shell": .9, "showShell": True}, {"reduceMotion": True, "hue": True, "frication": False}))
            elif kind == "place":
                change.update(facePlacement=pick("upper", "center", "lower"), faceScale=pick(.3, .62, 1.0), faceColor=pick(None, colour()), faceGlow=rng.random() < .6)
            elif kind == "lyrics":
                change.update(font=pick("Arial", "Helvetica Neue"), lineCount=pick(1, 2, 3), lyricPosition=pick("lower", "center"), sizeMode=pick("big", "default", "dense"))
            elif kind == "colours":
                change.update(accent=colour(), active=pick("#FFFFFF", colour()), inactive=pick("#9C9C9C", colour()), effectColors=pick(None, [colour() for _ in range(5)]))
            elif kind == "equaliser":
                change.update(waveform=pick("off", "center", "bottom", "side"), face=False)
            elif kind == "automation":
                change.update(automationPreset=pick(*app.visual_automation.PRESETS), automationIntensity=pick(.5, 1, 1.5), automationRoutes=pick(None, None, [
                    dict(source=pick("vocals", "drums", "bass", "instrument", "master"), feature=pick("intensity", "activity", "centroid", "event:transient", "nothing"),
                         layer=layer, parameter=parameter, amount=rng.uniform(-1, 1), attack=pick(0, .1), release=pick(0, .3), smoothing=pick(0, .2), hysteresis=pick(0, .1), threshold=pick(0, .2),
                         slew=pick(0, 4), offset=pick(0, -.2, .3), signed=rng.random() < .3, invert=rng.random() < .3, response=pick("linear", "soft", "exponential", "logarithmic", "compressed", "custom"),
                         curve=[[0, 0], [.4, .8], [1, .9]], gateSource=pick("", "vocals"), gateFeature="activity", gateInvert=rng.random() < .5, priority=rng.randrange(3),
                         inputMax=pick(1, 3000), combine=pick("add", "multiply", "max", "replace"))
                    for layer, parameter in (("image", "scale"), ("text", "glow"), ("visor", "y"), ("image", "hue"), ("particles", "emission"))]))
            elif kind == "party":
                change.update(director=False, compositionMode="legacy", extremeMode=False,
                              motionControls=dict(frame=False, lights=rng.random() < .8, hue=rng.random() < .8, lightsStrength=rng.random(), lightsSpeed=pick(.5, 1, 2), hueStrength=rng.random(), hueSpeed=rng.uniform(.3, 2)))
            else:
                change.update(director=False, motionControls=None, visualMode=pick("still", "ambient"), automationPreset="off", automationRoutes=None)
        current = app.normalise_settings({**current, **change})
        yield change, dict(current)


def pictures(tool, director, pixels, seed):
    """Every kind of generated picture, drawn by both. Returns (pictures, values, different values, largest step)."""
    rng = random.Random(seed)
    palette = lambda: [[rng.random() for _ in range(3)] for _ in range(5)]  # noqa: E731
    kinds = ("rings arcs rays rays-soft stripes zigzag grid grid-perspective lines frame border-glow bokeh light-leak orbs petals waves shards unknown").split()
    asked = [("soft_light", []), ("_slate", [])]
    for w, h in ((640, 360), (270, 480), (734, 734)):
        asked += [("backdrop", [palette(), rng.randrange(2 ** 31), w, h]), ("glyph_image", [palette(), w, h])]
        asked += [("motif_image", [kind, palette(), rng.choice((rng.randrange(99), rng.randrange(2 ** 31))), w, h, rng.choice((None, 360)), rng.random() < .5]) for kind in kinds]
    totals = [0, 0, 0, 0]
    with tempfile.TemporaryDirectory() as folder:
        rows = [{"path": f"{folder}/{i}.png", "function": name.lstrip("_"), "arguments": arguments} for i, (name, arguments) in enumerate(asked)]
        out = subprocess.run([tool, "song", "-"], input=json.dumps([{"do": "draw", "pictures": rows}]), capture_output=True, text=True, check=True).stdout
        if json.loads(out) != {"answer": True}:
            raise SystemExit(out)
        for row, (name, arguments) in zip(rows, asked):
            director._png(f"{folder}/p.png", getattr(director, name)(*arguments))
            a, b = pixels(f"{folder}/p.png"), pixels(row["path"])
            step = abs(a - b)
            totals = [totals[0] + 1, totals[1] + a.size, totals[2] + int((step > 0).sum()), max(totals[3], int(step.max()))]
            if step.max() > 1:
                print("picture", name, arguments[0] if name == "motif_image" else "", int(step.max()), int((step > 1).sum()), "of", a.size)
    return totals


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folders", nargs="*", type=Path)
    parser.add_argument("--tool", type=Path, required=True)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--looks", type=int, default=30)
    parser.add_argument("--seed", type=int, default=34)
    parser.add_argument("--python", action="store_true")
    parser.add_argument("--classic", action="store_true", help="only scenes as they were before E26")
    parser.add_argument("--trace", action="store_true", help="print Python's errors, and the looks that took the native side longest")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    os.environ["PROTOKE_RENDER_CLI"] = str((args.app / "Contents/MacOS/protokerender").resolve())
    os.environ["PROTOKE_PHONETIC_CLI"] = str((args.app / "Contents/MacOS/protokealign").resolve())
    if not args.python:
        os.environ["PROTOKE_DIRECTOR_CLI"] = str(args.tool.resolve())
    import app
    import numpy as np
    import platform_support
    import prepared_song
    import render_composition
    from song_oracle import difference, plain
    if render_composition.selected_renderer()[0] != "metal":
        raise SystemExit("The native renderer of this app cannot be used, so the curved visor would not be compared.")
    rng, failures = random.Random(args.seed), []
    totals = {"looks": 0, "curved": 0, "flat": 0, "planned": 0, "refused": 0, "earlierDirector": 0, "pictures": 0, "largestPixelStep": 0, "differentPixels": 0}
    seconds = {"python": 0.0, "native": 0.0}

    def pixels(path):
        out = subprocess.run([app.FFMPEG, "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgba", "-"], capture_output=True, check=True).stdout
        return np.frombuffer(out, np.uint8).astype(int)

    if not args.folders:
        made, values, different, step = pictures(args.tool, app.director, pixels, args.seed)
        print(json.dumps({"pictures": made, "values": values, "differentValues": different, "largestStep": step}))
        return step > 1
    with tempfile.TemporaryDirectory(prefix="composition-") as work:
        work = Path(os.path.realpath(work))
        caches = {name: work / name for name in ("python", "native")}
        platform_support.cache_dir = lambda: str(caches["python"])
        documents = [p for folder in args.folders for p in sorted(folder.rglob("Song.json")) if '"$path"' in p.read_text(encoding="utf-8")]
        for number, original in enumerate(documents):
            document = copied(original, work / f"song-{number}")
            p = prepared_song.read(document)
            cover = p["cover"]
            if not p.get("defaultCover") and not p.get("_directorArtwork"):
                # Analysing a picture is preparation. Both sides then keep it still.
                width, height = app.artwork._probe(app.FFPROBE, cover)
                p["_directorArtwork"] = ((cover, app.artwork.input_identity(cover)), {"protection": {"plate": cover, "mode": "static"}, "source": {"width": width, "height": height}})
            made = list(looks(rng, app, app.normalise_settings(dict(p["settings"])), args.looks))
            if args.classic:
                made = [(c, dict(s, director=True, compositionMode="legacy", directorGeneration="classic")) for c, s in made]
            measured = bool(p.get("evidence") and p.get("structure"))
            if not measured:            # planning scenes needs the music analysed, which is preparation too
                made = [(change, dict(s, director=False)) for change, s in made]
            wanted = []
            for change, settings in made:
                p["settings"] = settings
                words, lines = p["draft"].resolved() if p["draft"] else app.lyrics_engine.load_transcript(p["transcript"])
                started = time.perf_counter()
                try:
                    answer = app.studio_gpu_preview(p, words, lines, 0, "automatic")
                except Exception as error:  # noqa: BLE001
                    wanted.append({"error": f"{type(error).__name__}: {error}"})
                    if args.trace:
                        import traceback
                        traceback.print_exc()
                    continue
                seconds["python"] += time.perf_counter() - started
                if "fallback" in answer:
                    wanted.append({"error": answer["fallback"]})
                    continue
                folder = Path(p["_native_preview"])
                files = {f.name: f.read_bytes() for f in folder.iterdir() if f.suffix in (".ass", ".json") and f.name != "preview.words.json"}
                key = (p.get("_directionSnapshot") or {}).get("key") if settings["director"] else None
                wanted.append({"recipe": json.loads(json.dumps(answer["composition"])), "folder": str(folder), "files": files, "key": key})
            # Earlier plans are kept beside the song. The native side makes its own, and both files must be equal.
            scenes, kept = Path(p["audio"]).with_suffix(".scene.json"), None
            if scenes.exists():
                kept = scenes.read_bytes()
                scenes.unlink()
            out = work / f"native-{number}"
            ask = {"document": str(document), "do": "compose", "folder": str(out), "cache": str(caches["native"]), "looks": [{"settings": s} for _, s in made]}
            rules = {"document": str(document), "do": "look", "looks": [c for c, _ in made]}
            run = subprocess.run([args.tool, "song", "-"], input=json.dumps([ask, rules]), capture_output=True, text=True)
            if run.returncode:
                failures.append({"song": original.parent.name, "difference": run.stderr[-1500:]})
                continue
            answers, applied = (json.loads(line) for line in run.stdout.splitlines())
            if "error" in answers:
                failures.append({"song": original.parent.name, "difference": answers["error"]})
                continue
            if (made_here := scenes.read_bytes() if scenes.exists() else None) != kept:
                failures.append({"song": original.parent.name, "difference": "scene file: " + str(kept and made_here and difference(json.loads(kept), json.loads(made_here), "scene"))})
            for (change, _), got in zip(made, applied["answer"], strict=True):
                expected = dict(p["settings"], **prepared_song.read(document)["settings"])
                app.apply_look(expected, change)
                if found := difference(plain(json.loads(json.dumps(expected))), plain(got)):
                    failures.append({"song": original.parent.name, "look": change, "difference": "settings" + found})
            for index, ((change, settings), want, got) in enumerate(zip(made, wanted, answers["answer"], strict=True)):
                totals["looks"] += 1
                totals["earlierDirector"] += bool(settings["director"] and settings["compositionMode"] == "legacy" and settings["directorGeneration"] != "e26")
                if "error" in want or "error" in got:
                    totals["refused"] += 1
                    if ("error" in want) != ("error" in got):
                        failures.append({"song": original.parent.name, "index": index, "difference": f"{want.get('error')} | {got.get('error')}"})
                    continue
                seconds["native"] += got["seconds"]
                if args.trace and got["seconds"] > .2:
                    print("slow", index, round(got["seconds"], 3), change)
                place = Path(out / str(index))
                files = {f.name: f.read_bytes() for f in place.iterdir() if f.suffix in (".ass", ".json")}
                text = lambda value, folder, cache: json.loads(re.sub(r"\._cover_(\d+x\d+)_\w+\.png", r"cover-\1.png", json.dumps(value)).replace(json.dumps(str(folder))[1:-1], "@").replace(json.dumps(str(cache))[1:-1], "#"))  # noqa: E731
                # Earlier scenes analyse the picture again in Python. Here the saved analysis answers, from its own folder.
                same = lambda recipe: json.loads(re.sub(r'"[^"]*(/artwork/[0-9a-f]{24}/)', r'"#\1', json.dumps(recipe)))  # noqa: E731
                found = difference(plain(same(text(want["recipe"], want["folder"], caches["python"]))), plain(same(text(got["recipe"], place, caches["native"]))), "recipe")
                if not found and files.keys() != want["files"].keys():
                    found = f"files {sorted(files.keys() ^ want['files'].keys())}"
                for name in sorted(files) if not found else ():
                    if files[name] != want["files"][name]:
                        found = difference(want["files"][name].decode(), files[name].decode(), name)
                        break
                if not found and want["key"] and got["key"] != want["key"]:
                    found = f"key {want['key']} | {got['key']}"
                totals["planned"] += bool(want["key"])
                totals["curved"] += "visor.visor.json" in files
                totals["flat"] += "visor.ass" in files
                if found:
                    failures.append({"song": original.parent.name, "index": index, "difference": found, "look": change})
        drawn = {name: {f.name: f for f in (folder / "director").glob("*.png")} for name, folder in caches.items()}
        if extra := drawn["native"].keys() ^ drawn["python"].keys():
            failures.append({"pictures": sorted(extra)[:9]})
        for name in sorted(drawn["python"].keys() & drawn["native"].keys()):
            a, b = pixels(drawn["python"][name]), pixels(drawn["native"][name])
            step = int(abs(a - b).max()) if a.shape == b.shape else 255
            totals["pictures"] += 1
            totals["largestPixelStep"] = max(totals["largestPixelStep"], step)
            totals["differentPixels"] += int((a != b).sum()) if a.shape == b.shape else a.size
            if step > 1:
                failures.append({"picture": name, "step": step, "different": int((a != b).sum()) if a.shape == b.shape else "size"})
    for failure in failures[:12]:
        print(json.dumps(failure, ensure_ascii=False)[:700])
    summary = {"songs": len(documents), **totals, "seconds": {k: round(v, 2) for k, v in seconds.items()}, "different": len(failures)}
    print(json.dumps(summary))
    if args.output:
        args.output.write_text(json.dumps({**summary, "failures": failures[:100]}, indent=1) + "\n")
    return bool(failures)


if __name__ == "__main__":
    raise SystemExit(main())
