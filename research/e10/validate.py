"""Measure throughput, onset ambiguity, rendered envelope stability and parity."""

import json, subprocess, os
import numpy as np
from continuity import BASE, D, save
from passages import CASES, SR


def load(stem):
    return json.loads((D / (stem + ".json")).read_text())


def benchmark():
    result = {}
    for _ in range(3):
        for name in ("before", "after", "yodel"):
            spec = load(name + ".recipe")
            spec.update(width=1920, height=1080)
            recipe = D / (name + ".hd.recipe.json")
            recipe.write_text(json.dumps(spec))
            target = D / (name + ".hd.json")
            subprocess.run(
                [os.environ["E10_RENDER"], recipe, "--output", "-", "--metrics", target],
                stdout=subprocess.DEVNULL,
                check=True,
            )
            data = load(name + ".hd")
            result.setdefault(name, []).append(
                dict(fps=data["compositor"]["frameCount"] / data["renderSeconds"], metrics=data)
            )
    save("throughput.json", result)


def validate():
    metrics = {}
    for name in [*CASES, "before", "after", "geometry", "reduced"]:
        f = load(name + ".render")
        assert all(m == [0, 0] for m in f["previewDifferences"].values())
        streams = json.loads(
            subprocess.check_output(
                ["ffprobe", "-v", "error", "-show_streams", "-of", "json", D / (name + ".mp4")]
            )
        )["streams"]
        assert int(streams[0]["nb_frames"]) == f["frames"]
        if name not in ("before", "after"):
            assert abs(float(streams[1]["duration"]) - f["frames"] / 30) < 0.034
            rows = load(name + ".frames")["frames"]
            assert len(rows) == f["frames"]
            assert all(y["sample"] - x["sample"] == SR // 30 for x, y in zip(rows, rows[1:]))
            f.update(
                audioSeconds=float(streams[1]["duration"]),
                lightRange=[min(x["light"] for x in rows), max(x["light"] for x in rows)],
                maxLightDelta=float(max(abs(np.diff([r["light"] for r in rows])))),
                headRange=[min(x["head"] for x in rows), max(x["head"] for x in rows)],
            )
        metrics[name] = f
    old = load("before")
    new = load("after")

    def departure(trace):
        return next(x for x in reversed(trace["poses"]) if x[0] <= 1.1)

    assert abs(departure(old)[4]) < 0.3 and abs(departure(new)[4]) > 0.9
    lab = load("lab.frames")["frames"]
    reduced = load("reduced.frames")["frames"]
    assert all(
        r["aperture"] == s["aperture"] and r["skew"] == s["skew"] for r, s in zip(lab, reduced)
    )
    assert len({r["light"] for r in reduced}) == 1
    assert all(r["head"] == 0 for r in reduced)
    assert (
        np.ptp(
            [r["aperture"] for r in load("slow.frames")["frames"] if 209.2 < r["sample"] / SR < 215]
        )
        < 0.001
    )
    save("validation.json", metrics)
    raw = load("continuity")
    summary = {k: v for k, v in raw.items() if k not in ("test", "hold")}
    for split in ("test", "hold"):
        summary[split] = {
            name: {k: s["10" if "10" in s else "30"] for k, s in methods.items()}
            for name, methods in raw[split]["groups"].items()
            if name in ("sing", "read", "digital", "sustain") or "/sing/" in name
        }
    report = dict(
        configuration=load("dev"),
        acoustics=summary,
        alignment=load("alignment"),
        postHocBridge=load("bridge"),
        wordCheck=load("coverage"),
        retriggerNPredHit=json.loads((BASE / "audit.json").read_text())[
            "repeatedAttack_N_pred_hit"
        ],
        performance={
            k: v
            for k, v in load("chant").items()
            if k in ("graph", "matches", "controls", "selfTest")
        },
        cases={k: {i: j for i, j in v.items() if i != "grid"} for k, v in load("passages").items()},
        visual=metrics,
        medianNativeFPS={
            k: float(np.median([q["fps"] for q in rows])) for k, rows in load("throughput").items()
        },
        production=dict(automatic=False, detector=False, applicationChanged=False),
    )
    save("benchmark.json", report)
    print(report["medianNativeFPS"], sum(len(q["previewDifferences"]) for q in metrics.values()))


if __name__ == "__main__":
    benchmark()
    validate()
