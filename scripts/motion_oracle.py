"""Compare what the native Compatibility renderer tells FFmpeg with the Python reference.

    python scripts/motion_oracle.py --tool PROTOKE [--count N] [--seed N]

Made-up songs with every kind of beat motion: the filter graph, the timed commands and the list of
motions must be equal. The displacement maps may differ by one unit (1/1 pixel is a unit) where
two exponentials round apart, and how often that happens is printed. Cut subtitle tracks are compared too.
"""
import argparse
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lyrics_engine  # noqa: E402
import party_motion  # noqa: E402
import video_effects  # noqa: E402


def song(rng):
    duration = rng.uniform(4, 16)
    strength = [(i / 80, max(0, min(1, rng.gauss(.6, .3)))) for i in range(int(duration * 80))]
    at, beats = rng.uniform(0, 1), []
    while at < duration:
        beats.append(at)
        at += rng.choice((.3, .47, .5, .5, .62, 1.7))
    controls = rng.choice((None, dict(enabled=rng.sample(list(party_motion.EFFECT_LABELS)[1:], rng.randrange(9)), frame=True, frameStrength=rng.random(), frameSpeed=rng.choice((.5, 1, 2)),
                                      lights=rng.random() < .7, lightsStrength=rng.random(), lightsSpeed=rng.choice((.5, 1, 2)), hue=rng.random() < .7, hueStrength=rng.random(), hueSpeed=rng.uniform(.3, 2))))
    return dict(do="motion", settings=dict(visualMode="party", waveform=rng.choice(("off", "side")), partyEffect=rng.choice(list(party_motion.EFFECT_LABELS)), extremeMode=rng.random() < .4,
                                          accent="#%06x" % rng.getrandbits(24), motionControls=controls),
                strength=strength, beats=beats, seed=rng.randrange(2 ** 32), origin=rng.choice((0, rng.uniform(0, 3))), offset=rng.choice((0, 7)),
                duration=rng.uniform(2, duration), face=rng.choice((None, "/tmp/face.ass")), **dict(zip(("width", "height"), rng.choice(((1920, 1080), (640, 360), (360, 640))))))


def track(rng):
    rows = ["[Events]", "Format: Layer, Start, End, Style, Text"]
    for i in range(40):
        a = rng.uniform(0, 12)
        text = rng.choice(("Lyric,,0,0,0,,{\\k20}Hello, you", "Face,,0,0,0,,{\\move(%.3f,20.5,-30,%.1f)\\frz%.3f\\t(\\frz-1.250)}m 0 0" % (rng.uniform(0, 999), rng.uniform(0, 99), rng.uniform(-4, 4))))
        rows.append(f"Dialogue: 0,{lyrics_engine._ass_time(a)},{lyrics_engine._ass_time(a + rng.uniform(0, 3))},{text}")
    return dict(do="excerpt", text="\n".join(rows) + "\n", start=rng.uniform(0, 8), length=4.0)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tool", required=True)
    parser.add_argument("--count", type=int, default=60)
    parser.add_argument("--seed", type=int, default=34)
    options = parser.parse_args()
    rng, failures, values, moved, largest = random.Random(options.seed), [], 0, 0, 0
    with tempfile.TemporaryDirectory() as folder:
        asked = []
        for i in range(options.count):
            row = song(rng)
            asked.append({**row, "path": f"{folder}/{i}.raw", "equaliser": "/tmp/eq.ass" if row["settings"]["waveform"] != "off" else None})
        asked += [track(rng) for _ in range(options.count)]
        out = subprocess.run([options.tool, "song", "-"], input=json.dumps(asked), capture_output=True, text=True, check=True).stdout
        answers = [json.loads(line) for line in out.split("\n") if line]
        for number, (row, answer) in enumerate(zip(asked, answers)):
            if "answer" not in answer:
                failures.append(f"{number}: {answer}")
                continue
            answer = answer["answer"]
            if row["do"] == "excerpt":
                if answer != lyrics_engine.ass_excerpt(row["text"], row["start"], row["length"]):
                    failures.append(f"{number}: the cut track differs")
                continue
            settings, controls = row["settings"], row["settings"]["motionControls"]
            plan = party_motion.Plan.from_audio(row["strength"], row["beats"]).select(settings["partyEffect"], row["seed"], controls and controls["enabled"], controls["frameSpeed"] if controls else 1)
            made = party_motion.write_map(f"{folder}/p.raw", row, plan, row["duration"], origin=row["origin"], extreme=settings["extremeMode"], strength=controls["frameStrength"] if controls else 1)
            escaped = lambda path: path and "".join("\\" + c if c in "\\'[],;" else c for c in path.replace("\\", "\\\\").replace(":", "\\:").replace("'", "\\'"))  # noqa: E731
            filters, audio = video_effects.build_filter_graph(row, escaped("/a, b/it's [1]; 2:3.ass"), settings, face_path=row["face"], party_commands="/tmp/party.cmd", equaliser_path=row["equaliser"], motion_map=made)
            expected = dict(commands=video_effects.party_command_script(row["strength"], row["beats"], settings["extremeMode"], row["offset"], controls),
                            used=plan.used(row["origin"], row["duration"]), beats=list(plan.beats), filters=filters, audio=audio)
            for key, value in expected.items():
                if answer[key] != value:
                    at = next((i for i, (a, b) in enumerate(zip(answer[key], value)) if a != b), 0)
                    failures.append(f"{number} {settings['partyEffect']} {key}: {answer[key][at:at + 160]!r} against {value[at:at + 160]!r}")
            a, b = (np.fromfile(path, "<u2").astype(int) for path in (f"{folder}/p.raw", row["path"]))
            if a.size != b.size:
                failures.append(f"{number}: maps of {a.size} and {b.size}")
                continue
            step = abs(a - b)
            values, moved, largest = values + a.size, moved + int((step > 0).sum()), max(largest, int(step.max()))
            if step.max() > 1:
                failures.append(f"{number} {settings['partyEffect']}: a map is {step.max()} apart in {(step > 1).sum()} places")
    print(f"{options.count} songs and {options.count} cut tracks, {len(failures)} different. {moved} of {values} map values differ, by {largest} at most.")
    print(*failures[:12], sep="\n")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
