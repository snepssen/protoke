"""Fingerprint a development decision before any new retrospective evaluation."""

import sys
from pathlib import Path
from joint import DEV, EVAL, load, save, V, T, Z, R, sha


def manifest():
    files = [
        Path(n)
        for n in (
            "protocol.md",
            "joint.py",
            "initials.py",
            "recurrence.py",
            "experiment.py",
            "freeze.py",
        )
    ]
    paths = [Z / "runs.json", Z / "benchmark.json", R / "runs/e8/native/native_word_timeline.json"]
    for k in DEV + EVAL:
        paths.extend(
            [
                T / (k + ".npz"),
                Z / (k + "-decisions.json"),
                R / f"runs/e5b/grapheme/{k}-lead-music-fp16.npz",
                next((R / "corpora/annotation-e3").glob(k + "*/*annotations.json")),
            ]
        )
    return dict(
        source={str(p): sha(p) for p in files},
        inputs={str(p.relative_to(R)): sha(p) for p in paths},
    )


def check():
    frozen = load("frozen.json")
    assert manifest() == frozen["manifest"]
    assert load(V / "chosen.json") == {"cuts": frozen["cuts"], "variant": frozen["variant"]}
    assert load(V / "initial-cuts.json") == frozen["initial"]


if __name__ == "__main__":
    if sys.argv[1:] == ["lock"]:
        assert not Path("frozen.json").exists()
        save(
            "frozen",
            dict(
                **load(V / "chosen.json"),
                initial=load(V / "initial-cuts.json"),
                manifest=manifest(),
            ),
        )
    else:
        check()
