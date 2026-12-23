"""Existing production music channels on the full master, always on the song clock."""

import os, subprocess
from pathlib import Path
import numpy as np
from songs import track
from continuity import ROOT, D, save
import music_structure, stem_evidence


def source(k):
    if k in ("poor", "fresh"):
        f = Path(os.environ["SUNO_PRODUCTION"]) / (
            "FUN/Poor Decision.wav" if k == "poor" else "Experiments/Green Aura.wav"
        )
        return dict(
            master=f,
            lead=ROOT / "cache/vocals/Poor Decision-474ad370ecc6d2b0.wav" if k == "poor" else f,
        )
    return {role: Path(q["path"]) for role, q in track(k)["sources"].items()}


def structure(k):
    if (D / f"{k}.structure.json").exists():
        return
    f = source(k)
    lanes = {}
    for role in ["master", "lead"]:
        if role == "lead" and f[role] == f["master"]:
            continue
        samples = np.frombuffer(
            subprocess.check_output(
                [
                    "ffmpeg",
                    "-v",
                    "error",
                    "-i",
                    f[role],
                    "-ac",
                    "1",
                    "-ar",
                    str(stem_evidence.RATE),
                    "-f",
                    "f32le",
                    "-",
                ]
            ),
            "<f4",
        )
        if role == "master":
            duration = len(samples) / stem_evidence.RATE
        name = "vocals" if role == "lead" else role
        lanes[role] = dict(role=name, features=stem_evidence.features(samples, 480, name))
    s = music_structure.build(
        dict(
            sources=lanes,
            durationUs=round(duration * 1e6),
            stepUs=round(480e6 / stem_evidence.RATE),
        )
    )
    save(k + ".structure.json", s)
    print(k, s["duration"], s["tempo"]["bpm"], flush=True)


if __name__ == "__main__":
    for k in ("07", "01", "08", "05", "poor", "fresh"):
        structure(k)
