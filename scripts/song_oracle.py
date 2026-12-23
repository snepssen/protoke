"""Compare the native prepared-song answers with Python's, on real and made-up songs.

    python scripts/song_oracle.py --tool PROTOKE [--made-up N] [--seed N] [--output OUT.json] FOLDER...

Each FOLDER is searched for prepared songs (Song.json, as scripts/prepared_song_oracle.py leaves
them). Every song is asked for its track and its lyrics in each highlighting mode, size, format
and timeline, with and without a scene plan, and with hand timing. Made-up songs add overlaps,
second voices, syllables, sound groups, locks, untimed words and imported sound timing. Answers
must be equal, with integers and fractions kept apart. Songs are only read; hand timing is put
beside copies of the document.
"""
import argparse
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import app  # noqa: E402
import acoustic_pilot  # noqa: E402
import lyric_sync  # noqa: E402
import performance_timing  # noqa: E402
import prepared_song  # noqa: E402
import video_formats  # noqa: E402

WORDS = "love żółć 夜空 don't MMM a ill 'cause Straße ágil {brace} ha ha hallelujah никогда 한국어 e\u0301lan supercalifragilistic I".split()


def plain(value):
    """JSON as a client gets it, with 1 and 1.0 told apart."""
    if isinstance(value, dict):
        return {str(k): plain(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [plain(v) for v in value]
    if isinstance(value, float):
        return "f" + float(value).hex()
    if hasattr(value, "tolist"):
        return plain(value.tolist())
    return value


def difference(a, b, where=""):
    if type(a) is not type(b):
        return f"{where}: {a!r:.80} | {b!r:.80}"
    if isinstance(a, dict):
        if a.keys() != b.keys():
            return f"{where}: fields {sorted(a.keys() ^ b.keys())}"
        return next((d for k in a if (d := difference(a[k], b[k], f"{where}.{k}"))), None)
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{where}: {len(a)} | {len(b)} items"
        return next((d for i in range(len(a)) if (d := difference(a[i], b[i], f"{where}[{i}]"))), None)
    if a != b and isinstance(a, str) and "\n" in a:
        return next((f"{where} line {i}: {x} | {y}" for i, (x, y) in enumerate(zip(a.split("\n"), b.split("\n"))) if x != y), f"{where}: length")
    return None if a == b else f"{where}: {a!r:.120} | {b!r:.120}"


def made_up(rng, folder):
    """A prepared song that never was: every kind of word the timing core treats differently."""
    folder.mkdir()
    audio = folder / "Made. up.wav"
    with wave.open(str(audio), "wb") as out:
        out.setparams((1, 2, 8000, 0, "NONE", ""))
        out.writeframes(rng.randbytes(1600))
    lines, time = [], rng.uniform(0, 1)
    for _ in range(rng.randrange(1, 9)):
        line = []
        for _ in range(rng.randrange(1, 12)):
            text, length = rng.choice(WORDS), rng.choice((.01, .05, .1, .3, .7, 1.4)) * rng.uniform(.5, 1.5)
            start = max(0, time + rng.choice((0, 0, .02, .3, 1.4, -.01, -.2)))
            if rng.random() < .3:
                start, length = round(start, 2), round(length, 2) or .01
            word = {"text": text, "start": start, "end": start + length}
            if rng.random() < .15:
                word["timing_reliable"] = rng.random() < .2
            if rng.random() < .08:
                word["manual"] = True
            if rng.random() < .5:
                word.update(occurrenceID=f"asr:{len(line)}", kind="matched", timingStatus=rng.choice(("recognised", "acoustic", "manuallyLocked")))
            cuts = sorted({0, len(text), *(rng.randrange(len(text) + 1) for _ in range(rng.randrange(3)))})
            pieces = [text[a:b] for a, b in zip(cuts, cuts[1:])]
            step = length / len(pieces)
            parts = [{"text": p, "start": start + i * step, "end": start + (i + 1) * step} for i, p in enumerate(pieces)]
            parts[-1]["end"] = word["end"]
            if rng.random() < .5:
                word["supportedSyllables"] = [{**p, "graphemes": list(p["text"])} for p in parts]
            if rng.random() < .3:
                word["acousticPhones"] = [{"symbol": "a", "start": p["start"], "end": p["end"]} for p in parts]
            if rng.random() < .3:
                word["supportedGroups"] = [{**p, "verified": True, "source": "manual"} for p in parts]
            line.append(word)
            time = start + length
        lines.append(line)
    duration = time + rng.uniform(0, 2)
    performed = rng.random() < .7
    draft = lyric_sync.Draft(folder / "Made. up.sync.json", lines, duration)
    prepared = dict(audio=str(audio), cover=str(audio), name="Made up", out_dir=str(folder), out_path=str(folder / "Made. up.mp4"),
                    companions={"cover": None, "lyrics": None, "vocals": None}, transcript=None, duration=duration, reference="None",
                    lyrics=None, draft=draft, colour_seed=rng.getrandbits(32), defaultCover=True, evidence=None, acoustic=None,
                    folder=str(folder), mix=None, artwork=None, stages=[], analysis=None,
                    settings=app.normalise_settings({**app.DEFAULTS, "activeColors": rng.choice((None, ["#112233", "#AABBCC", "#FFD400"]))}))
    flat = [w for line in lines for w in line]
    if performed:
        prepared.update(performance={"lines": lines, "summary": {}, "version": 2}, performanceDraft=draft, timingSource="performance", generatedTimeline=True)
        observed = [[dict(w, kind="observation") for w in line] for line in lines[::-1]][::-1]
        prepared["observationDraft"] = lyric_sync.Draft(folder / "Made. up.observation.sync.json", observed, duration)
        rate, entries = rng.choice((44100, 48000)), []
        for w in flat:
            if rng.random() < .6:
                a, b = round(w["start"] * rate), round(w["end"] * rate)
                middle, cut = (a + b) // 2, max(1, len(w["text"]) // 2)
                parts = [{"text": w["text"][:cut], "startSample": a, "endSample": middle, "startKind": "published-word"},
                         {"text": w["text"][cut:], "startSample": middle, "endSample": b, "startKind": "observed-internal"}]
                entries.append({"text": w["text"], "startSample": a, "endSample": b,
                                "presentation": {m: parts for m in ("adaptive", "sound", "syllable") if rng.random() < .6}})
        prepared.update(acousticPilot={"status": "ready", "mode": rng.choice(acoustic_pilot.MODES)} if rng.random() < .7 else None,
                        pilotProjection={"masterRate": rate, "words": entries})
    if rng.random() < .3:
        rows = [{"index": i, "text": w["text"], "baselineReliable": bool(w.get("timing_reliable", True)), "baselineManual": bool(w.get("manual")),
                 "baselineMicroseconds": [round(w[k] * 1e6) for k in ("start", "end")],
                 **({"approvedStart": w["start"] + rng.choice((0, .01, .1)), "approvedEnd": w["end"]} if rng.random() < .5 else {}),
                 "syllables": w.get("supportedSyllables", [])} for i, w in enumerate(flat)]
        lyric_sync.write_json(folder / "Made. up.phonetics.json", {"karaoke": {
            "version": 1, "mode": rng.choice(("word", "syllable", "progressive")), "audioSHA256": performance_timing.identity(audio), "words": rows}})
    return prepared_song.write(prepared, folder)


def with_hand_timing(rng, document, folder):
    """A copy of the document whose hand timing is beside it, with a few of its words set."""
    folder.mkdir()
    data = json.loads(document.read_bytes())
    for name in data["files"]:
        shutil.copyfile(document.parent / name, folder / name)
    edited = False
    for row in (data["timing"][k] for k in ("written", "performance", "observation")):
        if row:
            path = folder / f"hand-{len(list(folder.iterdir()))}.sync.json"
            draft = lyric_sync.Draft(path, row["lines"], row["duration"])
            for _ in range(6):
                index = rng.randrange(len(draft.words))
                low, high = draft.bounds(index)
                try:
                    draft.save(index, None if rng.random() < .3 else [low + (high - low) * .1, low + (high - low) * rng.uniform(.3, .9)], revisit=True)
                    edited = True
                except ValueError:
                    pass
            row["edits"] = {"$path": str(path)}
    # Other files keep the places they had.
    for key, value in data["media"].items():
        if isinstance(value, dict) and "$file" in value:
            data["media"][key] = {"$path": str(document.parent / value["$file"])}
    for row in (data["acoustic"], data["timing"]["saved"] or {}):
        for key, value in row.items():
            if isinstance(value, dict) and "$file" in value:
                row[key] = {"$path": str(document.parent / value["$file"])}
    (folder / "Song.json").write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    return folder / "Song.json" if edited else None


def questions(rng, document):
    """(request, expected) for one song."""
    p = prepared_song.read(document)
    base, pilot, source = p["settings"], p.get("acousticPilot"), p.get("timingSource")
    looks = [dict(karaokePresentation=mode) for mode in (None, *performance_timing.MODES)]
    looks += [dict(sizeMode=rng.choice(("big", "default", "dense")), smartSize=rng.random() < .3, spacing=rng.choice(("tight", "normal", "wide")),
                   lineCount=rng.randrange(1, 6), lyricPosition=rng.choice(("lower", "center")), format=rng.choice(tuple(video_formats.VIDEO_FORMATS)),
                   waveform=rng.choice(("off", "center", "bottom", "side")), lineGap=rng.choice((.4, 1.2, 2)), accent="#a1b2C3",
                   effectColors=rng.choice((None, ["#111111", "#222222", "#333333"], ["#111111", "bad", "#333333", "#444444", "#555555"])),
                   activeColors=rng.choice((None, ["#112233", "#AABBCC", "#FFD400", 7]))) for _ in range(5)]
    plans = [None, {"typography": {"accent": "#00ff88", "active": "#eeeeee", "inactive": "#777777"},
                    "layout": {"composition": rng.random() < .6, "lyrics": [.06, rng.uniform(.5, .7), rng.uniform(.3, .88), rng.uniform(.1, .3)]}}]
    if snapshot := p.get("_directionSnapshot"):
        plans.append(snapshot["plan"])
    for look in looks:
        settings = {**base, **look}
        p["settings"] = settings
        ask = {"document": str(document), "settings": settings}
        if pilot and pilot.get("status") == "ready":
            ask["pilot"] = rng.choice(acoustic_pilot.MODES)
            p["acousticPilot"] = {**pilot, "mode": ask["pilot"]}
        if source:
            ask["timing"] = rng.choice(("performance", "observation"))
            app.use_timing_source(p, ask["timing"])
        count = len(p["draft"].words) if p["draft"] else 0
        word = rng.randrange(count) if count and rng.random() < .5 else None
        yield {**ask, "do": "track", "word": word}, app.studio_track(p, word)
        words, lines = p["draft"].resolved() if p["draft"] else app.lyrics_engine.load_transcript(p["transcript"])
        timeline = app.project_presentation(p, words, lines)
        for plan in plans:
            with tempfile.NamedTemporaryFile(suffix=".ass") as out:
                app.style_lyrics("", out.name, app.directed_style(settings, plan and {"plan": plan}), p["colour_seed"], timeline=timeline)
                yield {**ask, "do": "lyrics", "plan": plan}, Path(out.name).read_text(encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folders", nargs="*", type=Path)
    parser.add_argument("--tool", type=Path, required=True)
    parser.add_argument("--made-up", type=int, default=0)
    parser.add_argument("--seed", type=int, default=34)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    rng, rows, failures = random.Random(args.seed), {"track": 0, "lyrics": 0}, []
    with tempfile.TemporaryDirectory() as work:
        work = Path(os.path.realpath(work))
        documents = [found for folder in args.folders for found in sorted(folder.rglob("Song.json"))
                     if '"$path"' in found.read_text(encoding="utf-8")]        # a session's own, not a project's
        songs = [(path.parent.name, path) for path in documents] + [(f"made up {i}", made_up(rng, work / f"song-{i}")) for i in range(args.made_up)]
        for number, (name, document) in enumerate(songs):
            hand = with_hand_timing(rng, document, work / f"hand-{number}")
            for path in filter(None, (document, hand)):
                asked, expected = zip(*questions(rng, path))
                answers = subprocess.run([args.tool, "song", "-"], input=json.dumps(asked), capture_output=True, text=True, check=True).stdout.split("\n")
                for request, want, line in zip(asked, expected, answers, strict=False):
                    got = json.loads(line)
                    found = got.get("error") or difference(plain(json.loads(json.dumps(want, default=lambda v: v.tolist()))), plain(got["answer"]))
                    rows[request["do"]] += 1
                    if found:
                        failures.append({"song": name, "do": request["do"], "difference": found})
    for failure in failures[:12]:
        print(json.dumps(failure, ensure_ascii=False)[:600])
    summary = {"songs": len(songs), **rows, "different": len(failures)}
    print(json.dumps(summary))
    if args.output:
        args.output.write_text(json.dumps({**summary, "failures": failures[:100]}, indent=1) + "\n")
    return bool(failures)


if __name__ == "__main__":
    raise SystemExit(main())
