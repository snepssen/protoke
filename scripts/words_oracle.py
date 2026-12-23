"""Compare the native lyric sheets, lyric alignment and performed timing with Python's.

    python scripts/words_oracle.py --tool PROTOKE [--reports FOLDER ...] [--made N]

Reports are saved `*.phonetics.json` answers of the phoneme pass. Each is used with the words it was
made from and with N changed copies of them, so that rare rules are met too. The rest is generated.
"""
import argparse
import copy
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import lyrics_align  # noqa: E402
import performance_timing  # noqa: E402
import track_assets  # noqa: E402

LINES = ["[Verse 1]", "(whispered)", "  Hold — the line, I’m “here” ", "(ooh, ooh)", "[Chorus] (x2)", "Don't stop & go/slow", "**Lyrics**:", "Żółć kocham cię",
         "Straße STRASSE", "ＦＵＬＬ width", "", "a\u00a0b", "x_y #1", "## Style", "pop, dreamy", "Negative tags:", "[drop] mid [fx] line", "’cause it's—never", "[]", "\u0130stanbul ₂"]
TITLES = ["01 - Hold On", "1.Two Birds", "Hold On", "3) Émile", "٣ Three", "99", "7th Heaven", "Two  Birds!", "- dash", "12 12 Songs", "Straße", "A_b"]
RTF = [r"{\rtf1\ansi{\fonttbl{\f0 Arial;}}{\*\expandedcolortbl;;}\f0\fs24 Title\par First \uc0\u8217 line\'e9\par\u-10179?\u-8704? two\line three\tab x \{y\} \~z}",
       "{\\rtf1 Title\\\nLine \\u322 \\'92one\\\n{\\*\\generator Msftedit;}___\\\nNext\\\nwords here\\uc1\\u8230?}", r"{\rtf1 A\par b\u233\par c\\d\par}"]


def spoken(lines, rng):
    """What a recogniser might hear of written lines: gaps, slips, extra words, repeats."""
    words, at = [], rng.uniform(0, 3)
    for line in lines * rng.choice([1, 1, 2]):
        for text in line.split():
            kind = rng.random()
            if kind < .15:
                continue
            if kind < .3 and len(text) > 2:
                text = text[:-1] + rng.choice("aeszt")
            length = rng.choice([.03, .12, .3, .5])
            words.append({"text": text, "start": at, "end": at + length})
            at += length + rng.choice([-.05, 0, .02, .4, 2.5] if kind < .6 else [0, .05])
            if kind > .95:
                words.append({"text": rng.choice(["uh", "yeah", "-"]), "start": at, "end": at + .1})
                at += .1
        at += rng.uniform(0, 1)
    return sorted(({**w, "start": max(0., w["start"])} for w in words), key=lambda w: w["start"])


def source_words(report):
    """The words a report was made from, as published timing."""
    texts = [w["text"] for line in report["lyrics"]["lines"] for w in line["words"]]
    rate = report.get("sampleRate", 16000)
    words = []
    for text, timing in zip(texts, report["enhancement"]["words"]):
        span = (timing.get("baseline") or {}).get("span")
        if span:
            words.append({"text": text, "start": round(span["start"] / rate, 3), "end": round(span["end"] / rate, 3)})
    return words


def changed(words, rng):
    """Copies with overlaps, second voices, hand timing, unplaced words and whole-number times."""
    result = []
    for word in words:
        word, kind = dict(word), rng.random()
        if kind < .1:
            word["end"] += rng.choice([.03, .07, .2, 1.])
        elif kind < .15:
            word["timing_reliable"] = False
        elif kind < .2:
            word["manual"] = True
            word["end"] += rng.choice([0, .3])
        elif kind < .25:
            result.append({"text": "ooh", "start": word["start"] + rng.choice([0, .01, .05]), "end": word["end"] + rng.choice([-.01, .4])})
        elif kind < .3:
            continue
        elif kind < .33:
            word.update(start=int(word["start"]), end=int(word["start"]) + 1)
        elif kind < .36:
            word["supportedSyllables"] = [{"text": word["text"], "start": word["start"], "end": word["end"]}]
        result.append(word)
    return sorted(result, key=lambda w: w["start"]) if rng.random() < .8 else result


def events(report, words, rng):
    """The report with added and repeated passages over its words."""
    report = copy.deepcopy(report)
    rate, ids = report.get("sampleRate", 16000), [w["id"] for w in report["enhancement"]["words"]]
    rows = report.setdefault("performance", {}).setdefault("events", [])
    for number in range(rng.randrange(8)):
        first = rng.randrange(max(1, len(words)))
        run = words[first:first + rng.randrange(1, 5)]
        if run:
            rows.append({"id": f"made:{number}", "kind": rng.choice(["repeated", "added", "unidentified"]), "unit": "phrase", "acousticSimilarity": rng.choice([.8, .85, .95]),
                         "repeatOf": rng.choice(["x", None]), "text": " ".join(w["text"] for w in run), "sourceWordIDs": rng.choice([ids, ids[first:first + 4]]),
                         "span": {"start": int((run[0]["start"] - .01) * rate), "end": int((run[-1]["end"] + rng.choice([-.1, .01])) * rate)}})
    return report


def difference(a, b, where=""):
    if type(a) is not type(b):
        return f"{where}: {a!r:.80} | {b!r:.80}"
    if isinstance(a, dict):
        if list(a) != list(b):
            return f"{where}: fields {list(a)} | {list(b)}"
        return next((d for k in a if (d := difference(a[k], b[k], f"{where}.{k}"))), None)
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{where}: {len(a)} | {len(b)} items"
        return next((d for i in range(len(a)) if (d := difference(a[i], b[i], f"{where}[{i}]"))), None)
    return None if a == b else f"{where}: {a!r:.80} | {b!r:.80}"


def python(case):
    step = case["step"]
    try:
        if step == "track":
            made = track_assets.parse_track_lyrics(case["path"])
            return [made["title"], made["lines"]]
        if step == "album":
            return [[row["title"], row["lines"]] for row in lyrics_align.parse_lyric_sheet(case["path"]).values()]
        if step == "match":
            made = lyrics_align.match_track(lyrics_align.parse_lyric_sheet(case["path"]), case["audio"])
            return [made["title"], made["lines"]] if isinstance(made, dict) else list(made) if made else None
        if step == "clean":
            return track_assets.clean_reference_lines(case["lines"])
        if step == "align":
            made, stats = lyrics_align.corrected_json(case["heard"], case["lines"])
            return [[line["words"] for line in made["lines"]], stats["ref_words"], stats["matched"]]
        report = case.get("report") if "report" in case else performance_timing.read(Path(case["reportFile"]))
        lines, summary = performance_timing.project(report, case["raw"], case["baseline"], case["duration"], case["version"])
        return [lines, summary]
    except Exception as error:
        return {"error": str(error)}


def main():
    options = argparse.ArgumentParser()
    options.add_argument("--tool", required=True)
    options.add_argument("--reports", nargs="*", default=[])
    options.add_argument("--made", type=int, default=6)
    options.add_argument("--sheets", nargs="*", default=[])
    options = options.parse_args()
    rng, cases = random.Random(11), []
    with tempfile.TemporaryDirectory() as folder:
        def file(name, data):
            path = Path(folder) / name
            path.write_bytes(data if isinstance(data, bytes) else data.encode())
            return str(path)
        sheets = [file(f"{i} Title.rtf", text) for i, text in enumerate(RTF)] + options.sheets
        for number in range(200):
            title = rng.choice(TITLES)
            lines = [title, *(rng.choice(LINES) for _ in range(rng.randrange(1, 14)))]
            sheets.append(file(f"{number}.{rng.choice(['txt', 'md', 'rtf'])}", rng.choice(["\n", "\r\n", "\x0b", "\u2028"]).join(lines)))
            blocks = [f"\n {rng.choice(['___', '-----', '_-_ '])}\n".join("\n".join([rng.choice(TITLES), *rng.sample(LINES, 4)]) for _ in range(5))]
            sheets.append(file(f"album {number}.txt", blocks[0]))
        for path in sheets:
            cases += [{"step": "track", "path": path}, {"step": "album", "path": path},
                      *({"step": "match", "path": path, "audio": f"/x/{name}.wav"} for name in rng.sample([*TITLES, "Hold Onn", "Two Bird", "zzz"], 3))]
        for _ in range(400):
            lines = [rng.choice(LINES) for _ in range(rng.randrange(0, 25))]
            cases.append({"step": "clean", "lines": lines})
            cleaned = track_assets.clean_reference_lines(lines)
            cases.append({"step": "align", "lines": cleaned, "heard": [] if rng.random() < .05 else spoken(cleaned, rng)})
        reports = [path for place in options.reports for path in sorted(Path(place).rglob("*.phonetics.json"))]
        used = 0
        for path in reports:
            report = performance_timing.read(Path(path))
            if not (report.get("enhancement") or {}).get("words") or not report.get("lyrics"):
                continue
            words = source_words(report)
            if not words:
                continue
            used += 1
            length = max(w["end"] for w in words)
            cases.append({"step": "project", "reportFile": str(path), "raw": words, "baseline": words, "duration": length + 2, "version": 3})
            cases.append({"step": "project", "reportFile": str(path), "raw": words, "baseline": [], "duration": length + 2, "version": 3})
            for _ in range(options.made):
                raw, base = changed(words, rng), changed(words, rng)
                cases.append({"step": "project", "report": {} if rng.random() < .15 else events(report, words, rng), "raw": raw, "baseline": rng.choice([raw, base, []]),
                              "duration": rng.choice([length + 2, length - 3, int(length)]), "version": rng.choice([2, 3, 3])})
        request = Path(folder) / "request.json"
        request.write_text(json.dumps([{"do": "words", "cases": cases}]))
        ran = subprocess.run([options.tool, "song", str(request)], capture_output=True, text=True)
        if ran.returncode:
            sys.exit(ran.stdout[-500:] + ran.stderr[-1500:])
        answers = json.loads(ran.stdout)["answer"]
        tally, wrong = {}, 0
        for case, native in zip(cases, answers, strict=True):
            expected = python(case)
            row = tally.setdefault(case["step"], [0, 0, 0])
            row[0] += 1
            if isinstance(expected, dict):      # both refuse; the words are the app's own
                row[2] += 1
                bad = None if isinstance(native, dict) and "error" in native else f"Python refused ({expected['error']:.100}), native answered {native!r:.100}"
            else:
                bad = difference(expected, native)
            if bad:
                row[1] += 1
                wrong += 1
                if row[1] <= 4:
                    print(case["step"], {k: v for k, v in case.items() if k in ("path", "audio", "version", "reportFile")}, bad)
    print(f"{used} real reports")
    for step, (count, bad, refused) in tally.items():
        print(f"{step}: {count} compared, {bad} different, {refused} refused by both")
    sys.exit(bool(wrong))


if __name__ == "__main__":
    main()
