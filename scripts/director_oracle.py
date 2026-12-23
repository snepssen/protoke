"""Record request/plan pairs from the Python Auto Director for native parity.

Each case is `<n>.request.json` (what `protoke director plan` reads) and
`<n>.expected.json` (what the Python planner answers, in `write_json` form).
Sources: full-song structures from the local musical cache, the E10 research
structures, director snapshots from earlier studio runs, and synthetic
evidence, combined deterministically with real and synthetic lyrics, cached
artwork analyses, synthetic lead-pitch trajectories and the control grid.

    python scripts/director_oracle.py --out FOLDER [--research RUNS] [--cases N]
"""
import argparse
import hashlib
import json
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]

import director  # noqa: E402
import director_inputs  # noqa: E402
import platform_support  # noqa: E402
import music_structure  # noqa: E402
from test_director import synthetic_evidence  # noqa: E402

INTENSITY = list(director.INTENSITY)
CREATIVITY = list(director.CREATIVITY)
AESTHETICS = list(director.AESTHETICS) + ["unknown"]
FORMATS = [(1920, 1080), (1080, 1920), (1280, 720), (3840, 2160), (1080, 1080)]
TEST_ART = {"source": {"width": 1672, "height": 941},
            "protection": {"plate": "source.png", "text": [[[.06, .1], [.45, .1], [.45, .3], [.06, .3]]]}}


def unique(paths):
    seen, kept = set(), []
    for path in paths:
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest not in seen:
            seen.add(digest)
            kept.append(path)
    return kept


def structures(research):
    found = []
    cache = Path(platform_support.cache_dir()) / "musical" / "structure"
    for path in unique(sorted(cache.glob("*.json"))):
        found.append(("cache-" + path.stem[:8], json.loads(path.read_text())))
    if research:
        for path in sorted((research / "e10").glob("*.structure.json")):
            found.append(("e10-" + path.name.split(".")[0], json.loads(path.read_text())))
        snapshots = unique(sorted(research.glob("e2[6-9]/**/Direction.json")))
        for path in snapshots:
            data = json.loads(path.read_text())
            found.append(("snapshot-" + hashlib.sha256(path.read_bytes()).hexdigest()[:8], data["structure"]))
    found.append(("synthetic", music_structure.build(synthetic_evidence())))
    found.append(("synthetic-fast", music_structure.build(synthetic_evidence(bpm=174.0, seconds=40.0))))
    return [(name, s) for name, s in found if s.get("sections") and s.get("channels", {}).get("energy")]


def word_sets(research):
    sets = [("none", [])]
    if research:
        for name, rel in (("mom", "e30/inputs/mom/Maybe One More.words.json"),
                          ("pilot", "e28/inputs/pilot/Pilot performance.words.json")):
            path = research / rel
            if path.exists():
                sets.append((name, json.loads(path.read_text())))
    rng = random.Random(4)
    vocabulary = ["snow", "fire", "Ocean", "night", "love", "city", "bright", "don't", "café", "naïve",
                  "maybe", "one", "more", "time", "😀", "ice!", "neon", "dark", "sweet", "x" * 40]
    synthetic, t = [], 0.4
    for i in range(220):
        length = rng.choice([.12, .2, .31, .5, .82, 1.4])
        word = {"text": rng.choice(vocabulary), "start": round(t, 3), "end": round(t + length, 3)}
        if i % 17 == 0:
            word["manual"] = True
        if i % 23 == 0:
            word["timing_reliable"] = False
        synthetic.append(word)
        t += length + rng.choice([.02, .05, .1, .3, .5, .9])
    synthetic.append({"text": "untimed", "start": None, "end": None})
    sets.append(("synthetic", synthetic))
    dense = [{"text": "ta", "start": round(.5 + i * .11, 3), "end": round(.58 + i * .11, 3)} for i in range(300)]
    sets.append(("rapid", dense))
    return sets


def artworks():
    found = [("none", None), ("fixture", TEST_ART)]
    cache = Path(platform_support.cache_dir()) / "artwork"
    for path in unique(sorted(cache.glob("*/analysis.json"))):
        found.append(("art-" + path.parent.name[:8], json.loads(path.read_text())))
    return found


def trajectory(structure, rng, integer_noise):
    rate = rng.choice([1000, 48000])
    step = max(structure["grid"], .02)
    count = int(structure["duration"] / step)
    rows, pitch = [], 220.0
    for i in range(count):
        if rng.random() < .08:
            pitch *= rng.choice([.5, .94, 1.06, 2.0, 1.0])
        pitch = min(max(pitch, 60.0), 1400.0)
        voiced = rng.random() < .62
        rows.append({
            "sample": int(i * step * rate),
            "pitchHz": round(pitch * (1 + rng.uniform(-.01, .01)), 3) if voiced else None,
            "pitchStrength": round(rng.uniform(.4, 1.0), 3),
            "renewal": round(rng.uniform(0, 1), 3) if rng.random() < .9 else None,
            "frication": rng.choice([0, 1]) if integer_noise else round(rng.uniform(0, 1), 3),
            "relativeLevelDB": round(rng.uniform(-60, -5), 2),
        })
    return {"lane": rng.choice(["lead", "lead", "lead", "master"]), "rate": rate, "trajectory": rows}


def settings_for(rng):
    s = {"compositionMode": rng.choice(["auto", "artwork", "protogen", "hybrid", "legacy"]),
         "face": rng.choice([True, False]),
         "facePlacement": rng.choice(["upper", "center", "lower", "upper"]),
         "faceScale": rng.choice([.62, .45, 1, 1.3, .8]),
         "lineCount": rng.choice([1, 2, 2, 3, 5]),
         "lyricPosition": rng.choice(["lower", "center", "upper"]),
         "compositionSide": rng.choice(["auto", "left", "right", "auto"]),
         "artworkFraming": rng.choice(["auto", "cover", "fit", "auto"])}
    if rng.random() < .25:
        s["compositionFace"] = False
    if rng.random() < .2:
        del s["lineCount"]
    return s


def request(structure, words, art, rng, native, previous=None, locks=(), still=False):
    width, height = rng.choice(FORMATS)
    controls = {"intensity": rng.choice(INTENSITY), "creativity": rng.choice(CREATIVITY),
                "aesthetic": rng.choice(AESTHETICS), "seed": rng.choice([1, 2, 7, 11, rng.randrange(2 ** 31)]),
                "profile": rng.choice(list(director_inputs.PROFILES)),
                "reducedMotion": rng.random() < .25, "reducedFlashing": rng.random() < .7,
                "artwork": rng.choice(list(director_inputs.ART)), "pitch": rng.choice(list(director_inputs.PITCH)),
                "locks": list(locks), "width": width, "height": height}
    has_art = art is not None and rng.random() < .85
    identity = {"master": "m" * 8, "cover": "c" * 8 if has_art else None, "stems": [], "words": "w"}
    composition = ({"settings": settings_for(rng), "hasArtwork": has_art} if rng.random() < .75 or still else None)
    return {"structure": structure, "words": words, "artwork": art,
            "character": {"enabled": rng.choice([True, False, None]), "expression": rng.choice(["classic", "performer"])},
            "native": native, "identity": identity, "controls": controls, "composition": composition,
            "previous": previous, "still": still}


def answer(req):
    """What the Python studio computes for this request (see app.direction_for)."""
    c = req["controls"]
    layout = None
    if req["composition"] is not None:
        layout = director.composition_layout(req["composition"]["settings"], req["artwork"], req["words"],
                                             c["width"], c["height"], has_artwork=req["composition"]["hasArtwork"])
    if req["still"]:
        return {"plan": director.static_plan(layout)}
    spec = director_inputs.Inputs.from_analysis(req["structure"], req["words"], req["artwork"], req["character"],
                                                req["native"], req["identity"])
    plan = director.plan26(spec, intensity=c["intensity"], creativity=c["creativity"], aesthetic=c["aesthetic"],
                           profile=c["profile"], seed=c["seed"], reduced_motion=c["reducedMotion"],
                           reduced_flashing=c["reducedFlashing"], artwork_mode=c["artwork"], pitch=c["pitch"],
                           locks=c["locks"], previous=req["previous"], width=c["width"], height=c["height"],
                           composition=layout)
    return {"plan": plan, "structure": spec.structure, "summary": director.summary(plan)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--research", type=Path)
    parser.add_argument("--cases", type=int, default=160)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    songs, lyrics, arts = structures(args.research), word_sets(args.research), artworks()
    rng = random.Random(2031)
    manifest = []

    def save(name, req, describe):
        try:
            expected = json.dumps(answer(req), ensure_ascii=False)
        except (KeyError, TypeError, ValueError):
            expected = '{"error": true}'
        (args.out / f"{name}.request.json").write_text(json.dumps(req, ensure_ascii=False), encoding="utf-8")
        (args.out / f"{name}.expected.json").write_text(expected, encoding="utf-8")
        manifest.append({"case": name, **describe, "error": expected == '{"error": true}',
                         "sha256": hashlib.sha256(expected.encode()).hexdigest()})
        return expected

    n = 0
    for index in range(args.cases):
        song_name, structure = songs[index % len(songs)]
        words_name, words = lyrics[rng.randrange(len(lyrics))]
        art_name, art = arts[rng.randrange(len(arts))]
        native = trajectory(structure, rng, rng.random() < .3) if rng.random() < .35 else {}
        still = rng.random() < .05
        req = request(structure, words, art, rng, native, still=still)
        describe = {"structure": song_name, "words": words_name, "artwork": art_name,
                    "native": native.get("lane", "none"), "still": still}
        expected = save(f"{n:03d}", req, describe)
        n += 1
        # Regenerate with locks against that plan, as the studio does.
        if not still and expected != '{"error": true}' and index % 4 == 0:
            locks = rng.sample(list(director_inputs.LOCKS), rng.randrange(1, 4))
            follow = json.loads(json.dumps(req))
            follow["previous"] = json.loads(expected)["plan"]
            follow["controls"]["locks"] = locks
            follow["controls"]["seed"] = rng.randrange(2 ** 31)
            if rng.random() < .5:
                follow["controls"]["aesthetic"] = rng.choice(AESTHETICS)
            save(f"{n:03d}", follow, {**describe, "locks": locks})
            n += 1
    # Refusals: an unknown intensity or creativity raises KeyError in plan26.
    bad = request(songs[0][1], [], None, random.Random(1), {})
    bad["controls"]["intensity"] = "extreme"
    save(f"{n:03d}", bad, {"structure": songs[0][0], "refusal": "intensity"})
    n += 1
    bad["controls"]["intensity"], bad["controls"]["creativity"] = "low", "wild"
    save(f"{n:03d}", bad, {"structure": songs[0][0], "refusal": "creativity"})
    (args.out / "manifest.json").write_text(json.dumps({"python": sys.version.split()[0], "cases": manifest}, indent=1))
    print(f"{len(manifest)} cases from {len(songs)} structures, {len(lyrics)} lyric sets, {len(arts)} artworks")


if __name__ == "__main__":
    main()
