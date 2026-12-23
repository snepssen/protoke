#!/usr/bin/env python3
"""Time full-song look edits through the real studio service (development tool).

Starts `app.py --native-service` exactly as the Mac app does, prepares one
song (reusing its sidecars, so no recognition runs), then sends the live
preview request for a sequence of look edits. Writes per-request wall time
and the service's own per-step timings (PROTOKE_PREVIEW_PROFILE).

    python scripts/profile_look_edit.py --audio SONG.wav --out DIR [--face] [--curved]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

EDITS = [
    ("baseline", {}),
    ("font", {"font": "Avenir Next"}),
    ("colour", {"active": "#FF4FA3"}),
    ("position", {"lyricPosition": "center"}),
    ("lines-1", {"lineCount": 1}),
    ("lines-2", {"lineCount": 2}),
    ("size", {"sizeMode": "large"}),
    ("face-glow", {"faceGlow": False}),
    ("face-colour", {"faceColor": "#38E1FF"}),
    ("face-size", {"faceScale": .5}),
    # Auto Director controls, sent as the app sends them (api/studio/director,
    # then a preview). They accumulate; "regenerate" draws a random seed.
    ("seed", {"directorSeed": 12345}),
    ("intensity", {"directorIntensity": "high"}),
    ("aesthetic", {"directorAesthetic": "wild"}),
    ("creativity", {"directorCreativity": "maximum"}),
    ("regenerate", {"regenerate": True}),
]
DIRECTOR_EDITS = {"seed", "intensity", "aesthetic", "creativity", "regenerate"}


def recipe_identity(composition):
    """The recipe with each asset path replaced by the asset's SHA-256."""
    def walk(value):
        if isinstance(value, dict):
            return {k: (hashlib.sha256(Path(v).read_bytes()).hexdigest()
                        if k == "asset" and isinstance(v, str) and os.path.exists(v) else walk(v))
                    for k, v in value.items()}
        if isinstance(value, list):
            return [walk(v) for v in value]
        return value
    return hashlib.sha256(json.dumps(walk(composition or {}), sort_keys=True).encode()).hexdigest()


def call(api, path, body=None):
    request = urllib.request.Request(api["url"] + "/" + path, headers={"X-Protoke-Token": api["token"]})
    if body is not None:
        request.data = json.dumps(body).encode()
        request.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(request, timeout=300) as response:
        return json.loads(response.read())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--audio", required=True)
    ap.add_argument("--cover")
    ap.add_argument("--lyrics")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--face", action="store_true")
    ap.add_argument("--curved", action="store_true")
    ap.add_argument("--repeat", type=int, default=3)
    ap.add_argument("--python", default=sys.executable)
    ap.add_argument("--edits", help="comma-separated subset of edits to send (default: all)")
    ap.add_argument("--tag", help="name for output files")
    ap.add_argument("--start", default="{}", help="JSON settings merged before preparing")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    tag = args.tag or (("protogen-curved" if args.curved else "protogen-flat") if args.face else "artwork")
    chosen = [edit for edit in EDITS if not args.edits or edit[0] in args.edits.split(",")]
    steps = args.out / f"steps-{tag}.csv"
    steps.unlink(missing_ok=True)
    env = dict(os.environ, PROTOKE_PREVIEW_PROFILE=str(steps))
    with tempfile.TemporaryDirectory() as scratch, open(args.out / f"service-{tag}.log", "w") as log:
        ready = Path(scratch) / "ready.json"
        service = subprocess.Popen([args.python, "-B", "-u", str(ROOT / "app.py"), "--native-service", str(ready)],
                                   stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, env=env)
        try:
            while not ready.exists():
                if service.poll() is not None:
                    raise SystemExit("service exited")
                time.sleep(0.1)
            time.sleep(0.2)
            api = json.loads(ready.read_text())
            defaults = call(api, "api/defaults")
            settings = {"face": args.face, "reuseJson": True, "separateVocals": False, "renderer": "metal"}
            if args.face:
                settings.update(compositionMode="protogen", faceExpression="For posting", faceStyle="matrix",
                                faceVisor="curved" if args.curved else "flat")
            settings.update(json.loads(args.start))
            track = {"audio": args.audio, "cover": args.cover, "lyrics": args.lyrics, "face": args.face}
            started = time.perf_counter()
            job = call(api, "api/studio/prepare", {**settings, "tracks": [track], "recognise": True, "interruptible": True})["jobId"]
            while True:
                state = call(api, f"api/status/{job}")
                if state.get("errors"):
                    raise SystemExit(f"prepare failed: {state['errors']}")
                if not state.get("preparing") and state.get("review") and state["review"][0]:
                    break
                time.sleep(0.5)
            prepare_seconds = time.perf_counter() - started
            rows = []
            for round_ in range(args.repeat):
                for label, change in chosen:
                    body = {"jobId": job, "track": 0, "position": 60.0, "renderer": "metal", **settings, **change}
                    before = steps.read_text().count("\n") if steps.exists() else 0
                    t0 = time.perf_counter()
                    planned = None
                    if label in DIRECTOR_EDITS:
                        planned = call(api, "api/studio/director", {"jobId": job, "track": 0, **change})
                        body = {"jobId": job, "track": 0, "position": 60.0, "renderer": "metal"}
                    director_seconds = time.perf_counter() - t0
                    reply = call(api, "api/studio/gpu-preview", body)
                    wall = time.perf_counter() - t0
                    size = len(json.dumps(reply))
                    assets = {}
                    for layer in ((reply.get("composition") or {}).get("layers") or []):
                        if layer.get("asset") and os.path.exists(layer["asset"]):
                            assets[layer["kind"]] = hashlib.sha256(Path(layer["asset"]).read_bytes()).hexdigest()
                    new = steps.read_text().splitlines()[max(1, before):] if steps.exists() else []
                    rows.append({"round": round_, "edit": label, "wallSeconds": round(wall, 4), "responseBytes": size,
                                 "steps": {line.split(",")[1]: float(line.split(",")[2]) for line in new if line.count(",") == 2},
                                 "fallback": reply.get("fallback"), "assets": assets,
                                 "recipe": recipe_identity(reply.get("composition")),
                                 "directorSeconds": round(director_seconds, 4) if planned else None,
                                 "plan": planned.get("plan") if planned else None})
                    print(f"{tag} r{round_} {label:12s} {wall:6.3f}s  " + " ".join(f"{k}={v:.3f}" for k, v in rows[-1]["steps"].items()))
            (args.out / f"look-edits-{tag}.json").write_text(json.dumps({"prepareSeconds": prepare_seconds, "defaultsKeys": len(defaults), "rows": rows}, indent=1))
        finally:
            service.stdin.close()
            try:
                service.wait(timeout=10)
            except subprocess.TimeoutExpired:
                service.kill()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
