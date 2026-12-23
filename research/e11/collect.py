"""Aggregate recorded measurements. No recordings, raw words or preset values in benchmark.json."""

import re
from studio import U, save
from pairs import load


def read(path):
    return load(U / (path + ".json"))


def main():
    renders = {f.stem: load(f) for f in U.glob("*.render.json")}
    comparisons = [x for r in renders.values() for x in r["previewDifferences"].values()]
    assert len(renders) == 36 and comparisons and all(x == [0, 0] for x in comparisons)
    body = read("final/track")
    assert all(
        read(tag + "/track")["words"] == body["words"]
        for tag in ("qualified", "candidate", "reopen")
    )
    assert read("reopen/track")["evidence"] == body["evidence"]
    assert (
        (U / "final/12-visor.ass").read_bytes()
        == (U / "reopen/12-visor.ass").read_bytes()
        == (U / "studio-input/Maybe One More.face.ass").read_bytes()
    )
    time = (U / "cold.cost").read_text()
    cold = dict(
        read("cold-metrics"),
        wall=float(re.search(r"([.0-9]+) real", time)[1]),
        rssBytes=int(re.search(r"(\d+)  maximum resident set size", time)[1]),
    )
    checks = (U / "browser-final.log").read_text().splitlines()
    assert len(checks) == 18 and all("samples @" in s for s in checks)
    replay = (U / "replay.log").read_text().splitlines()
    assert all(s + " exact" in replay for s in ("alignment", "continuity", "coverage"))
    data = dict(
        schema="protoke.e11-benchmark/1",
        reference="98d10f8",
        app=read("final/Protoke.app/Contents/Resources/Backend/build-info"),
        retrospective=True,
        replay="E10 group and alignment scores and coverage matched",
        timingUnit="milliseconds",
        wordTimingsPromoted=False,
        edges=read("edges"),
        groups=read("groups"),
        words=read("words"),
        edgeProcess=read("cpu"),
        projection=read("projection"),
        cold=cold,
        voiceEvents=body["evidence"]["events"],
        displayWords=len(body["words"]),
        modelBytes=dict(musicInt8=587455736, vocabulary=11566),
        render=dict(
            qualified=read("qualified/preview"),
            E11=read("final/preview"),
            cancelThenRetry=read("candidate/summary"),
            reopen=read("reopen/summary"),
            identicalVisorTrack=True,
            identicalDisplayWords=True,
            visorComparisons=len(comparisons),
            visorDifferences=0,
            clips=renders,
            played=len(checks),
        ),
        artwork=read("artwork"),
        protected=read("art-check/protected-metrics"),
        portable=read("portable/conformance"),
    )
    save(U / "benchmark.json", data)
    print(cold)


if __name__ == "__main__":
    main()
