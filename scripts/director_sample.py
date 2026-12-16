"""Render a short directed sample of a song (development and validation tool).

Runs the same chain as the app: stem evidence -> musical structure (+ acoustic timeline if given) ->
scene plan -> recipe v1 -> native Metal renderer, then muxes the original master excerpt.
The excerpt is cut from the full-song recipe by shifting its time points, so the choreography is the
same one a full export would use.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import app  # noqa: E402
import director  # noqa: E402
import music_structure  # noqa: E402
import render_composition  # noqa: E402


def shift(points, start, length):
    a, b = int(start * 1e6), int((start + length) * 1e6)
    from render_composition import recipe  # noqa: F401
    out = []
    import bisect
    times = [p["time"] for p in points]

    def at(t):
        i = bisect.bisect_right(times, t)
        if i == 0:
            return points[0]["value"]
        if i >= len(points):
            return points[-1]["value"]
        p, q = points[i - 1], points[i]
        return p["value"] + (q["value"] - p["value"]) * (t - p["time"]) / (q["time"] - p["time"])
    out.append({"time": 0, "value": round(at(a), 5)})
    out += [{"time": p["time"] - a, "value": p["value"]} for p in points if a < p["time"] < b]
    out.append({"time": b - a, "value": round(at(b), 5)})
    return out


def excerpt(recipe, start, length):
    r = json.loads(json.dumps(recipe))
    r["duration"] = int(length * 1e6)
    for s in r.get("signals", []):
        s["values"] = shift(s["values"], start, length)
    for layer in r["layers"]:
        for k, pts in (layer.get("curves") or {}).items():
            layer["curves"][k] = shift(pts, start, length)
    r.pop("cues", None)
    return r


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("audio")
    ap.add_argument("out", type=Path)
    ap.add_argument("--cover")
    ap.add_argument("--timeline")
    ap.add_argument("--lyrics-ass")
    ap.add_argument("--artwork-json", help="output of artwork analysis (subject, background, rim)")
    ap.add_argument("--intensity", default="moderate")
    ap.add_argument("--creativity", default="moderate")
    ap.add_argument("--aesthetic", default="elegant")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--start", type=float, default=60)
    ap.add_argument("--length", type=float, default=20)
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--height", type=int, default=720)
    ap.add_argument("--reduced-motion", action="store_true")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    settings = app.studio_settings({})
    settings.update(automationPreset="electronic", stemMode="master", director=True)
    job = {"log": [], "_report": lambda e: None}
    t0 = time.time()
    evidence, _ = app.prepare_evidence(job, a.audio, settings)
    structure = music_structure.analyse(evidence, a.timeline, app.FFMPEG)
    t1 = time.time()
    words = []
    if a.timeline:
        words = json.loads(Path(a.timeline).read_text())["words"]
    artwork = json.loads(Path(a.artwork_json).read_text()) if a.artwork_json else None
    plan = director.plan(structure, intensity=a.intensity, creativity=a.creativity, aesthetic=a.aesthetic,
                         seed=a.seed, words=words, acoustic=bool(a.timeline), artwork=artwork,
                         has_artwork=bool(a.cover), reduced_motion=a.reduced_motion, width=a.width, height=a.height)
    t2 = time.time()
    duration = structure["duration"]
    profile = {"width": a.width, "height": a.height}
    direction = {"plan": plan, "structure": structure, "artwork": artwork, "acoustic": bool(a.timeline),
                 "cache": str(Path(app.platform_support.cache_dir()) / "director")}
    full = render_composition.recipe(profile, duration, a.cover, a.lyrics_ass, settings=settings, direction=direction)
    t3 = time.time()
    clip = excerpt(full, a.start, a.length)
    tag = f"{a.aesthetic}-{a.intensity}-{a.creativity}-s{a.seed}" + ("-reduced" if a.reduced_motion else "")
    (a.out / f"plan-{tag}.json").write_text(json.dumps(plan, indent=1))
    scene = a.out / f"composition-{tag}.json"
    scene.write_text(json.dumps(clip))
    video = a.out / f"video-{tag}.mp4"
    cli = Path(__file__).resolve().parent.parent / "macos/.build/release/protokerender"
    metrics = a.out / f"metrics-{tag}.json"
    r = subprocess.run(["/usr/bin/time", "-l", str(cli), str(scene), "--output", str(video), "--metrics", str(metrics)],
                       capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(r.stderr[-2000:])
    peak = next((int(l.split()[0]) for l in r.stderr.splitlines() if "maximum resident set size" in l), 0)
    t4 = time.time()
    final = a.out / f"{Path(a.audio).stem}-{tag}.mp4"
    subprocess.run([app.FFMPEG, "-y", "-v", "error", "-i", str(video), "-ss", str(a.start), "-t", str(a.length),
                    "-i", a.audio, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k",
                    "-shortest", str(final)], check=True)
    video.unlink()
    print(json.dumps({"output": str(final), "plan": director.summary(plan), "analysis_s": round(t1 - t0, 2),
                      "plan_s": round(t2 - t1, 3), "compile_s": round(t3 - t2, 2), "render_s": round(t4 - t3, 2),
                      "render_peak_mb": round(peak / 2**20), "layers": len(clip["layers"]),
                      "signals": len(clip.get("signals", [])), "recipe_kb": round(len(json.dumps(full)) / 1024)}, indent=1))


if __name__ == "__main__":
    main()
