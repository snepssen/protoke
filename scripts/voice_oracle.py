"""Compare `protoke voice` with the Python it replaces, bit for bit.

Songs are measured both ways as a full mix and as a separated vocal, with
their tempo. Timelines (`protoke.acoustic-performance/2`), musical structures
and cached musical features are read from files; made-up ones cover what real songs
rarely hold. Nothing is written except the report.

    python scripts/voice_oracle.py --tool PROTOKE --out REPORT.json \
        [--audio FILE...] [--timelines FILE...] [--structures FILE...] [--features FILE...] [--synthetic 200]
"""
import argparse
from array import array
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import random
import shutil
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]

import face_audio  # noqa: E402
import native_voice  # noqa: E402
import performance_evidence  # noqa: E402
import video_effects  # noqa: E402

FIELDS = ("times", "levels", "activity", "attack", "release", "continuity", "light", "noise", "classes")


def bits(values):
    return array("d", values).tobytes()


def differing(a, b):
    if len(a) != len(b):
        return f"{len(a)} against {len(b)} values"
    count = sum(bits([x]) != bits([y]) for x, y in zip(a, b))
    return count and f"{count} of {len(a)}, by up to {max(abs(x - y) for x, y in zip(a, b)):g}"


def audio(path, ffmpeg):
    rows = []
    levels, rate = face_audio.envelope(path, ffmpeg)
    for isolated in (False, True):
        began = time.perf_counter()
        native = native_voice.measure(path, isolated)
        seconds = time.perf_counter() - began
        strengths = face_audio._moving_average(levels, 6) if isolated else face_audio.voiced_strength(levels, rate)
        row = {"case": f"{Path(path).name}: {'vocal' if isolated else 'mix'}", "frames": len(levels), "seconds": round(seconds, 3)}
        row["different"] = "no native answer" if native is None else differing(native[0], levels) or differing(native[1], strengths)
        rows.append(row)
    samples = video_effects.decode_for_tempo(path, ffmpeg)
    expected, native = video_effects.estimate_tempo_and_phase(samples, 400.0), native_voice.tempo(path, 90)
    rows.append({"case": f"{Path(path).name}: tempo {expected[0]}", "frames": len(samples),
                 "different": native != expected and f"{native} against {expected}"})
    return rows


def evidence(name, timeline, stem, structure):
    try:
        if timeline["schema"] != "protoke.acoustic-performance/2":
            raise ValueError("Another schema is refused by `project` before the evidence is built.")
        expected = performance_evidence.Evidence(timeline, [{"role": "vocals"}] if stem else [], structure, native=False)
    except (TypeError, KeyError, ValueError, IndexError, OverflowError):
        expected = None
    native = native_voice.evidence(timeline, not stem, structure)
    row = {"case": f"{name}: {'vocal' if stem else 'mix'}{', structure' if structure else ''}", "refused": expected is None}
    if expected is None or native is None:
        row["different"] = (expected is None) != (native is None) and "only one of the two answered"
        return row
    row["frames"], row["groove"] = len(expected.times), bool(expected._groove)
    wrong = [key for key in FIELDS if key != "classes" and differing(native[key], getattr(expected, key))]
    wrong += ["classes"] * (native["classes"] != expected.classes)
    a, b = native["_groove"], expected._groove
    if bool(a) != bool(b) or a and (a[0] != b[0] or bits(v for p in a[1] for v in p) != bits(v for p in b[1] for v in p)):
        wrong.append("groove")
    row["different"] = ", ".join(wrong) or False
    return row


def shared(path):
    """One cached feature file, on every clock the evidence uses."""
    import numpy as np
    import visual_automation
    rows, data = [], dict(np.load(path))
    if "intensity" not in data or "activity" not in data:
        return rows
    for step, offset in ((10_000, 0), (20_000, 123_457), (10_000, -98_765), (23_220, 7)):
        source, document = {"features": data, "offsetUs": offset}, {"stepUs": step, "durationUs": len(data["intensity"]) * step + 31_000}
        clock = np.arange(0, document["durationUs"], 1e6 / face_audio.FRAME_RATE)
        native = native_voice.shared(document, source)
        expected = [visual_automation.signal(document, source, f, clock).tolist() for f in ("intensity", "activity")]
        rows.append({"case": f"{path.name[:16]}: {step} µs at {offset}", "frames": len(clock), "different":
                     "no native answer" if native is None else differing(native[0], expected[0]) or differing(native[1], expected[1])})
    return rows


def made_up(index):
    """A timeline and structure with odd clocks, silence, overlaps, and sometimes a fault."""
    rng = random.Random(4100 + index)
    n = rng.choice([1, 2, 7, rng.randrange(20, 900)])
    hop, rate = rng.choice([.01, .02, 512 / 44100, .16, 1e-3]), rng.choice([44100, 48000, 8000, 22050])

    def wave(low, high):
        rows = [(rng.uniform(.1, 9), rng.uniform(0, 6)) for _ in range(3)]
        return [low + (high - low) * (.5 + sum(math.sin(i * hop * f + p) for f, p in rows) / 6) for i in range(n)]
    f0 = [v if v > 130 else 0 for v in wave(20, rng.choice([420, 1500]))]
    channels = dict(origin=rng.choice([0, hop / 2, -.3, 1.5]), hop=hop, level=wave(-60, -8) if index % 9 else [-20] * n, f0=f0,
                    voicing=wave(.2, 1.1), high=wave(-70, -20), low=wave(-50, -10), flatness=wave(-45, -10),
                    centroid=[(h or 900) + d for h, d in zip(f0, wave(-90, 600))])
    events = []
    for _ in range(rng.randrange(14)):
        a = rng.uniform(-.2, n * hop * 1.1)
        b = a + rng.choice([0., -.05, rng.uniform(0, 2)])
        events.append(dict(start=a, end=b, detectionConfidence=rng.uniform(-.1, 1.2), linkedWords=rng.choice([[], ["w"], None, [3]]),
                           articulationOnsets=[rng.uniform(a, max(a, b)) for _ in range(rng.randrange(4))],
                           unvoiced=[dict(start=a - .02, end=a + .1)] if rng.random() < .5 else []))
    timeline = dict(schema=performance_evidence.SCHEMA if index % 23 == 22 else "protoke.acoustic-performance/2", sampleRate=rate,
                    duration=n * hop, channels=channels, events=events)
    grid = rng.choice([.1, .05, .25])
    m = max(1, int(n * hop / grid))
    beats = sorted(rng.uniform(0, m * grid) for _ in range(rng.choice([0, 1, 2, 30])))
    if len(beats) > 4:
        beats[3] = beats[2]
    structure = dict(grid=grid, events=[dict(kind="beat", time=t) for t in beats] + [dict(kind="drop", time=1.)],
                     tempo=dict(local=[dict(time=t * 4., confidence=rng.random()) for t in range(rng.choice([0, 1, 5]))]),
                     sections=[dict(start=t, tags=rng.choice([{}, {"quiet": .8}, {"breakdown": 1, "quiet": .1}])) for t in ([], [0.], [0., 1.2])[index % 3]],
                     channels={k: [rng.random() for _ in range(m)] for k in ("energy", "bass", "drums")})
    if index % 17 == 16:
        structure["channels"]["bass"] = []
    if index % 19 == 18:
        channels["f0"] = channels["f0"][:-1] + [None]
    return timeline, structure if index % 2 else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tool", required=True)
    parser.add_argument("--out", required=True, type=Path)
    for name in ("audio", "timelines", "structures", "features"):
        parser.add_argument(f"--{name}", nargs="*", default=[])
    parser.add_argument("--synthetic", type=int, default=200)
    args = parser.parse_args()
    os.environ["PROTOKE_DIRECTOR_CLI"] = os.path.abspath(args.tool)
    ffmpeg = shutil.which("ffmpeg")
    read = lambda path: json.loads(Path(path).read_text(encoding="utf-8"))  # noqa: E731
    structures = [read(p) for p in args.structures] or [None]
    jobs = [lambda p=p: audio(p, ffmpeg) for p in args.audio]
    for i, path in enumerate(args.timelines):
        jobs += [lambda p=path, s=stem, m=music: [evidence(Path(p).name[:16], read(p), s, m)]
                 for stem in (True, False) for music in (None, structures[i % len(structures)])]
    jobs += [lambda p=p: shared(Path(p)) for p in args.features]
    jobs += [lambda i=i, s=stem: [evidence(f"made up {i}", made_up(i)[0], s, made_up(i)[1])] for i in range(args.synthetic) for stem in (True, False)]
    with ThreadPoolExecutor(4) as pool:
        rows = [row for found in pool.map(lambda job: job(), jobs) for row in found]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(rows, indent=1))
    wrong = [row for row in rows if row["different"]]
    print(f"{len(rows) - len(wrong)} of {len(rows)} cases identical, {sum(row.get('frames', 0) for row in rows)} values per channel, "
          f"{sum(bool(row.get('refused')) for row in rows)} refused by both")
    for row in wrong[:20]:
        print(" ", row["case"], "->", row["different"])
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(main())
