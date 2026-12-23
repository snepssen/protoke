"""Record what the Python character code answers, for native parity.

Each case is `<name>.request.json`, what `protoke character` reads, and
`<name>.expected.json`, Python's answer to the same inputs:

* `visor-*`: poses and LED track (`face_performance`, `face_visor`)
* `flat-*`:  timed drawings (`face_visemes`, `face_expression`, `face_render`)
* others:    LED masks alone, from recorded poses

Synthetic songs vary every input: lyrics with hand edits, measured phones and
untimed words, a plain vocal level or full acoustic evidence, music, stems,
director scenes, face dials and controls. `--pilot` adds real E24 analyses and
`--captured` real songs captured from the service. Mask requests already in the
folder are kept and answered again.

    python scripts/character_oracle.py --out FOLDER [--jobs 6] [--pilot runs/e24] [--captured runs/e32/capture]
"""
import argparse
import hashlib
import json
import math
import pickle
import random
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT)]

import face_expression  # noqa: E402
import face_performance  # noqa: E402
import face_presets  # noqa: E402
import face_render  # noqa: E402
import face_visor  # noqa: E402
import native_character  # noqa: E402
import performance_evidence  # noqa: E402
from face_audio import VocalTrack  # noqa: E402
from face_shapes import Eye, Face, Mouth, VISEMES  # noqa: E402

TEXT = ("maybe one more little rocket shh yodel wave fire mommy through Straße ÉTOILE naïve don't 100 you "
        "ooooh beautiful queue rhythm a I İstanbul 東京 thrash").split()
PHONES = ["ɑ", "ˈiː", "ʃ", "b", "t", "ɹ", "ẽ", "θ", "ˌoʊ", "x"]


def lyrics(rng, duration):
    words, at = [], rng.uniform(.1, 2)
    while at < duration - 1.5:
        length = rng.choice([rng.uniform(.03, .2), rng.uniform(.2, .7), rng.uniform(.7, 2.4)])
        word = {"text": rng.choice(TEXT), "start": at, "end": at + length}
        kind = rng.random()
        if kind < .10:
            word["timing_reliable"] = False
        elif kind < .16:
            word[rng.choice(["manual", "manualUntimed"])] = True
        elif kind < .24:
            word[rng.choice(["timingStatus", "status"])] = rng.choice(["manuallyLocked", "manuallyVerified", "deliberatelyUntimed", "recognised"])
        elif kind < .30:
            word["visemes"] = [{"start": at + length * .1, "end": at + length * .6, "shape": rng.choice([*VISEMES, "nope"])},
                               {"start": at + length * .6, "end": at + length * rng.choice([.9, 1.2]), "shape": "oo"}, "odd"]
        if rng.random() < .25:
            edges = sorted(rng.uniform(at, at + length) for _ in range(4))
            word["acousticPhones"] = [{"symbol": rng.choice(PHONES), "start": a, "end": b} for a, b in zip(edges, edges[1:])]
        words.append(word)
        at += length + rng.choice([0., .03, .1, .25, .6, 1.5, 4.5])
    return words


def waves(rng, count, rate, low, high):
    parts = [(rng.uniform(.1, 9), rng.uniform(0, 6)) for _ in range(3)]
    return [low + (high - low) * (.5 + sum(math.sin(i / rate * f + p) for f, p in parts) / 6) for i in range(count)]


def track(rng, duration):
    count = int(duration * 50)
    levels = [max(0., v) for v in waves(rng, count, 50, -.4, 1.1)]
    return VocalTrack(levels, [min(1., v * rng.uniform(.7, 1.2)) for v in levels], threshold=rng.choice([.12, .5]))


def evidence(rng, duration):
    rate, hop = rng.choice([44100, 48000]), rng.choice([.01, .02, 512 / 44100])
    count = int(duration / hop)
    f0 = [v if v > 130 else 0. for v in waves(rng, count, 1 / hop, 20, rng.choice([420, 1500]))]
    channels = dict(origin=rng.choice([0., hop / 2]), hop=hop, level=waves(rng, count, 1 / hop, -60, -8), f0=f0,
                    voicing=waves(rng, count, 1 / hop, .2, 1.1), high=waves(rng, count, 1 / hop, -70, -20),
                    low=waves(rng, count, 1 / hop, -50, -10), flatness=waves(rng, count, 1 / hop, -45, -10),
                    centroid=[(h or 900) + d for h, d in zip(f0, waves(rng, count, 1 / hop, -90, 600))])
    events, at = [], rng.uniform(0, 1)
    while at < duration - 1:
        end = at + rng.uniform(.08, 2.2)
        events.append(dict(start=at, end=end, detectionConfidence=rng.uniform(.2, 1.), linkedWords=rng.choice([[], ["w"]]),
                           articulationOnsets=[rng.uniform(at, end) for _ in range(rng.randrange(4))],
                           unvoiced=[dict(start=at, end=at + (end - at) * .2)] if rng.random() < .4 else []))
        at = end + rng.choice([.02, .1, .5, 1.6])
    timeline = dict(schema="protoke.acoustic-performance/2", sampleRate=rate, duration=duration, channels=channels, events=events)
    structure = None
    if rng.random() < .6:
        beat, grid = 60 / rng.uniform(80, 170), .1
        n = int(duration / grid)
        structure = dict(grid=grid, events=[dict(kind="beat", time=i * beat) for i in range(int(duration / beat))],
                         tempo=dict(local=[dict(time=t, confidence=rng.random()) for t in range(0, int(duration), 4)]),
                         sections=[dict(start=0., tags={}), dict(start=duration / 2, tags={"quiet": .8, "breakdown": .3})],
                         channels={k: waves(rng, n, 10, 0, 1) for k in ("energy", "bass", "drums")})
    result = performance_evidence.project(timeline, rng.random() < .8, None, structure, rng.random() < .8)
    if result is None:
        raise RuntimeError("The synthetic evidence was refused.")
    return result


def resting_face(rng, index):
    names = list(face_expression.EXPRESSIONS)
    dials = face_presets.from_expression(names[index % len(names)])
    if index % 3 == 0:
        dials = dict(eye=dict(zip(dials["eye"], (1., .55, 1.2, .196, .25, .84))),
                     mouth=dict(zip(dials["mouth"], (.84, 0., .62, .42, .42, .855))), sharpness=.85)
    elif index % 3 == 1:
        for group in ("eye", "mouth"):
            for key in dials[group]:
                dials[group][key] = round(dials[group][key] + rng.uniform(-.3, .3), 3)
        dials["sharpness"] = rng.choice([0., .3, 1.])
    return face_presets.to_face(dials)


def song(index, pilots):
    """The arguments the service would pass, for one synthetic song."""
    rng = random.Random(9100 + index)
    duration = rng.uniform(9, 22)
    words = lyrics(rng, duration) if index % 7 else []
    vocals = (evidence, track, evidence, lambda *_: None)[index % 4](rng, duration)
    music = SimpleNamespace(waveform=[round(v) for v in waves(rng, int(duration * 50), 50, -10, 105)], origin=rng.choice([0., .25]),
                            bands=[[rng.randrange(101) for _ in range(22)] for _ in range(int(duration * 20))] if rng.random() < .6 else [])
    stems = {"sources": {k: dict(role=k, offsetUs=rng.choice([0, 120000]), features=dict(intensity=waves(rng, int(duration * 25), 25, 0, 1)))
                         for k in ("drums", "bass", "vocals")}, "stepUs": 40000} if rng.random() < .5 else None
    native = projection = None
    if pilots and index % 5 == 0:
        pilot = json.loads(Path(pilots[index // 5 % len(pilots)]).read_text(encoding="utf-8"))
        native, projection = pilot["analysis"], pilot["projection"]
        words = [dict(text=w["text"], start=w["startSample"] / projection["masterRate"], end=w["endSample"] / projection["masterRate"])
                 for w in projection["words"]] + [w for w in words if w["start"] > 15]
    controls = rng.choice([None, {}, {"hue": True, "eyes": 1., "head": .9}, {"reduceMotion": True}, {"reduceFlashing": False, "glow": 1.},
                           {"pulses": False, "register": False}, {"frication": False, "low resonance": False, "brightnessMin": .9, "brightnessMax": .5}])
    settings = dict(visorSeed=rng.choice([1729, 0, rng.randrange(2**31)]), faceBlink=rng.choice([None, 2., 5, 9.]), faceMotion=rng.choice([1., .3, 2]),
                    faceVocals=rng.random() < .85, faceColumns=rng.choice([36, 24, 64]), visorControls=controls,
                    visorPerformance=rng.choice(list(face_performance.PROFILES)))
    scenes = None
    if rng.random() < .6:
        starts = sorted([0.] + [rng.uniform(0, duration) for _ in range(rng.randrange(5))])
        scenes = dict(scenes=[dict(start=s, character=dict(movement=rng.uniform(.2, 1.5), gaze=rng.uniform(-3, 3), light=rng.uniform(.5, 1.4))
                                   ) for s in starts])
        if rng.random() < .15:
            scenes["scenes"][0]["character"] = None
    tempo = (rng.uniform(70, 185), rng.uniform(0, .5), rng.uniform(.2, 2.4))
    cues = face_performance.Cues(vocals, rng.choice([music, music, None]), native, stems)
    return rng, resting_face(rng, index), words, duration, settings, cues, tempo, projection, scenes


def captured(path):
    data = pickle.loads(path.read_bytes())
    eye, mouth, sharpness = data["resting"]
    vocals = VocalTrack.__new__(VocalTrack)
    vocals.__dict__.update(data["cues"]["vocals"][1])
    cues = face_performance.Cues(vocals, SimpleNamespace(**data["cues"]["music"]), data["cues"]["native"], None)
    return (random.Random(1), Face(Eye(*eye), Mouth(*mouth), sharpness), data["words"], data["duration"], data["settings"], cues,
            data["tempo"], data["projection"], data["intent"])


def flat_document(motion, scale):
    """A `FaceMotion` in the shape `protoke character flat` answers."""
    order, rows = {}, []
    for (start, end, _, light, first, last), drawing in zip(motion.segments, motion.drawn(scale)):
        rows.append([float(v) for v in (start, end, *first, *last)] + [light, order.setdefault(drawing, len(order))])
    return {"segments": rows, "drawings": list(order)}


def masks(request):
    rest = request["rest"]
    resting = Face(Eye(*rest["eye"]), Mouth(*rest["mouth"]), rest["sharpness"])
    poses = []
    for row in native_character.unpack(request["poses"]):
        mouth = resting.mouth if row[0] else Mouth(*row[1:7])
        poses.append(face_performance.Pose(mouth, row[7:9], row[9:11], row[11:14], row[14:16], row[16:19], 0., 0., 0., ""))
    performance = SimpleNamespace(resting=resting, poses=poses, rate=request["sampleRate"], config={})
    return face_visor.compile_motion(performance, {"faceColumns": request["columns"]})


def record(job):
    out, name, source, pilots = job
    if source is None:
        request = json.loads((out / f"{name}.request.json").read_text(encoding="utf-8"))
        answer = masks(request)
    else:
        rng, resting, words, duration, settings, cues, tempo, projection, scenes = \
            song(source, pilots) if isinstance(source, int) else captured(source)
        inputs = (words, duration, settings, cues, tempo, projection)
        if name.startswith("visor"):
            request = native_character.visor_request(resting, settings, native_character.performance_row(*inputs, intent=scenes))
            answer = face_visor.compile_motion(face_performance.Performance(resting, *inputs, intent=scenes), settings)
        else:
            # The service passes the song's own length and clock separately.
            length = duration + rng.choice([0., .013, -.4])
            performer = rng.random() < .4
            options = dict(style=rng.choice(["matrix", "solid"]), motion=rng.choice([1., .22, 0.]), columns=rng.choice([36, 20, 48]),
                           tempo=rng.choice([None, tempo[0]]), beat_phase=tempo[1], beat_confidence=tempo[2], blink_every=rng.choice([5., 1., 12.]),
                           reduced=rng.random() < .15, manual_tempo=rng.random() < .3)
            row = native_character.performance_row(*inputs, intent=scenes) if performer else None
            scale = face_render.unit_scale_for(rng.choice(["landscape", "portrait"]), rng.choice([.62, .41, 1.2]))
            request = native_character.flat_request(resting, words, length, row, cues.vocals, **options)
            request["flat"]["scale"] = scale
            dials = dict(eye=dict(zip(Eye.__slots__, resting.eye.values())), mouth=dict(zip(Mouth.__slots__, resting.mouth.values())))
            original = face_presets.resolve
            face_presets.resolve = lambda *_: resting       # the exact face, whatever the preset limits
            try:
                motion = face_render.face_motion(words, length, vocals=cues.vocals, dials=dials, character=face_performance.Performance(
                    resting, *inputs, intent=scenes) if performer else None, **options)
            finally:
                face_presets.resolve = original
            answer = flat_document(motion, scale)
        (out / f"{name}.request.json").write_text(json.dumps(request, ensure_ascii=False), encoding="utf-8")
    text = json.dumps(answer, ensure_ascii=False)
    (out / f"{name}.expected.json").write_text(text, encoding="utf-8")
    return {"case": name, "count": len(answer.get("frames", answer.get("segments"))), "sha256": hashlib.sha256(text.encode()).hexdigest()}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--songs", type=int, default=80)
    parser.add_argument("--pilot", type=Path)
    parser.add_argument("--captured", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    pilots = sorted(str(p) for p in args.pilot.glob("*-4*k-native.json")) if args.pilot else []
    real = sorted(args.captured.glob("*.pkl"))[:2] if args.captured else []
    jobs = [(args.out, f"{kind}-{n:03}", n, pilots) for kind in ("visor", "flat") for n in range(args.songs)]
    jobs += [(args.out, f"{kind}-{p.stem}", p, pilots) for kind in ("visor", "flat") for p in real]
    made = {job[1] for job in jobs}
    jobs += [(args.out, p.name[:-13], None, pilots) for p in sorted(args.out.glob("*.request.json"))
             if p.name[:-13] not in made and not p.name.startswith(("visor-", "flat-"))]
    with ProcessPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(record, jobs))
    (args.out / "manifest.json").write_text(json.dumps({"cases": rows}, indent=1))
    for kind in ("visor", "flat"):
        chosen = [r for r in rows if r["case"].startswith(kind)]
        print(f"{kind}: {len(chosen)} cases, {sum(r['count'] for r in chosen)} frames or segments")
    print(f"masks: {len(rows) - len(made)} cases")


if __name__ == "__main__":
    main()
