"""Recompute E10 detector and lattice results from the frozen weights, audio and recognised words."""

from pathlib import Path
import os, json, subprocess, sys, shutil

root = Path(os.environ["PROTOKE_RESEARCH_ROOT"])
ref = root / "benchmarks/2026-12-16-e10"
work = Path(os.environ["E11_DIR"]) / "replay"
work.mkdir(exist_ok=True)
original = root / "runs/e10"
for p in (original / "input", *original.glob("*.native.json")):
    if not (work / p.name).exists():
        (work / p.name).symlink_to(p)
for name in ["dev.json", "continuity.pt"]:
    shutil.copyfile(ref / name, work / name)
for argv in [["continuity.py", "evaluate"], ["recovery.py"]]:
    subprocess.run(
        [sys.executable, *argv],
        env=dict(os.environ, E10_DIR=str(work)),
        cwd=Path(__file__).resolve().parents[1] / "e10",
        check=True,
    )
for file in ("continuity", "alignment", "coverage"):
    a, b = [json.loads((f / (file + ".json")).read_text()) for f in (work, ref)]
    if file == "continuity":
        a, b = [{k: d[k]["groups"] for k in ("test", "hold")} for d in (a, b)]
    assert a == b, file
    print(file, "exact")
