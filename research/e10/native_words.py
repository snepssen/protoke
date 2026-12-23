"""No annotations or spelling hints passed to Parakeet or the qualified native pass."""

import os, subprocess, json, shutil
from pathlib import Path
import transcribe
from features import ROOT, OUT

D = Path(os.environ["E10_DIR"])
for name in [
    "MPUR/sing/02",
    "JTAN/sing/07",
    "SAMF/sing/09",
    "MCUR/sing/10",
    "VKOW/sing/19",
    "ZHIY/sing/14",
]:
    src = next(
        (base / "input" / (name + ".wav"))
        for base in (OUT, D)
        if (base / "input" / (name + ".wav")).exists()
    )
    stem = D / name[:4]
    raw = stem.with_suffix(".raw.json")
    if not raw.exists():
        words = transcribe.transcribe(str(src), "mlx-parakeet", ffmpeg=shutil.which("ffmpeg"))
        raw.write_text(
            json.dumps(
                [
                    dict(text=w["text"].strip(), start=w["start"], end=w["end"])
                    for w in words
                    if w["text"].strip()
                ]
            )
        )
    target = stem.with_suffix(".native.json")
    if not target.exists():
        subprocess.run(
            [
                os.environ["E10_ALIGN"],
                "perform",
                "--audio",
                src,
                "--transcript",
                raw,
                "--model-dir",
                ROOT / "cache/models/music-lyrics/5a75dac46091289a9040ac88fca5cf288ea85699",
                "--cache",
                D / "native-cache",
                "--output",
                target,
            ],
            check=True,
        )
    print(name, len(json.loads(target.read_text())["words"]), flush=True)
