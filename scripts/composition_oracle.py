"""Record request/composition pairs from `director.compile_plan` for native parity.

Uses the plans the director oracle recorded (scripts/director_oracle.py). Each
case is `<n>.request.json` (what `protoke director compile` reads) and
`<n>.expected.json` (the Python layers, signals and the images they need).
Images are recorded by file name and drawing key, not drawn.

    python scripts/composition_oracle.py --plans DIRECTOR_ORACLE --out FOLDER
"""
import argparse
import hashlib
import json
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT)]

import director  # noqa: E402

CACHE = "/protoke-cache/director"


DRAWING = ("backdrop", "motif_image", "soft_light", "glyph_image", "_slate")


def answer(request):
    """`compile_plan` with drawing replaced by a record of what it asked for."""
    assets = []
    originals = {name: getattr(director, name) for name in DRAWING + ("asset",)}

    def recorder(name):
        # motif_image(kind, palette, seed, w, h, unit=, clear_centre=)
        return lambda *values, **named: {"function": name.strip("_"), "arguments": [*values, *named.values()]}

    def record(cache, name, key, make):
        text = json.dumps(key)
        path = str(Path(cache) / f"{name}-{hashlib.sha256(text.encode()).hexdigest()[:20]}.png")
        if path not in [row["path"] for row in assets]:
            assets.append({"path": path, **make()})
        return path

    for name in DRAWING:
        setattr(director, name, recorder(name))
    director.asset = record
    try:
        layers, signals = director.compile_plan(
            request["plan"], request["structure"], cover=request["cover"], lyrics=request["lyrics"],
            face=request["face"], equaliser=request["equaliser"], artwork=request["artwork"],
            acoustic=request["acoustic"], cache=request["cache"], duration=request["duration"])
    finally:
        for name, value in originals.items():
            setattr(director, name, value)
    return {"layers": layers, "signals": signals, "assets": assets}


def with_overlay(artwork, rng):
    """Analyses cached before the protection pass lack plates; give some the full set of roles."""
    if artwork is None or rng.random() < .4:
        return artwork
    artwork = json.loads(json.dumps(artwork))
    protection = artwork.setdefault("protection", {})
    protection.setdefault("plate", "/art/plate.png")
    protection.setdefault("overlay", "/art/overlay.png")
    if rng.random() < .7:
        protection.setdefault("safeMotion", "/art/safe.png")
    if rng.random() < .15:
        protection["mode"] = "static"
    return artwork


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--plans", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    rng = random.Random(3102)
    manifest = []
    def write(name, request):
        plan, body = request["plan"], answer(request)
        expected = json.dumps(body, ensure_ascii=False)
        (args.out / f"{name}.request.json").write_text(json.dumps(request, ensure_ascii=False), encoding="utf-8")
        (args.out / f"{name}.expected.json").write_text(expected, encoding="utf-8")
        manifest.append({"case": name, "layers": [layer["kind"] for layer in body["layers"]],
                         "assets": [row["function"] for row in body["assets"]], "still": bool(plan.get("still")),
                         "signals": [row["id"] for row in body["signals"]],
                         "composition": (plan.get("layout") or {}).get("composition"),
                         "sha256": hashlib.sha256(expected.encode()).hexdigest()})

    for source in sorted(args.plans.glob("*.request.json")):
        name = source.name.split(".")[0]
        planned = json.loads((args.plans / f"{name}.expected.json").read_text())
        if "plan" not in planned:
            continue
        asked = json.loads(source.read_text())
        plan, structure = planned["plan"], planned.get("structure", {})
        artwork = with_overlay(asked["artwork"], rng)
        request = {"plan": plan, "structure": structure, "artwork": artwork,
                   "cover": "/art/cover.png" if asked["identity"]["cover"] else None,
                   "lyrics": rng.choice(["/work/lyrics.ass", "/work/lyrics.ass", "/work/lyrics.ass", None]),
                   "face": rng.choice(["/work/face.visor.json", None]),
                   "equaliser": rng.choice([None, None, "/work/bars.ass"]),
                   "acoustic": bool(plan.get("acoustic")), "cache": CACHE,
                   "duration": structure.get("duration", 10.0)}
        cases = [(name, request)]
        if int(name) % 3 == 0 and not plan.get("still"):
            # The pre-E26 generation: schema 1, no layout or budgets.
            c = asked["controls"]
            legacy = director.plan(structure, intensity=c["intensity"], creativity=c["creativity"], aesthetic=c["aesthetic"],
                                   seed=c["seed"], words=asked["words"], acoustic=plan.get("acoustic"), artwork=artwork,
                                   has_artwork=bool(request["cover"]), reduced_motion=c["reducedMotion"],
                                   width=c["width"], height=c["height"])
            old_art = json.loads(json.dumps(artwork)) if artwork else None
            if old_art and rng.random() < .6:
                old_art.pop("protection", None)
                old_art.setdefault("subject", "/art/subject.png")
                old_art.setdefault("rim", [f"/art/rim-{n}.png" for n in range(rng.choice([3, 6]))])
            cases.append((name + "-legacy", {**request, "plan": legacy, "artwork": old_art}))
        for name, request in cases:
            write(name, request)
    (args.out / "manifest.json").write_text(json.dumps({"cases": manifest}, indent=1))
    print(f"{len(manifest)} compositions")


if __name__ == "__main__":
    main()
