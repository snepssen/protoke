"""Consolidate paired metrics after checking frozen inputs and native evidence parity."""

from pathlib import Path
import json, sys
from evidence import T, U, R, load, dump, DEV, EVAL, track, native
from pairs import load as read
from songs11 import compare_words
import e4_reconcile as e4


def replay():
    root = R / "benchmarks/2026-12-17-e11"
    result = {}
    for key in ("words", "proposals", "links", "groups", "edges"):
        result[key] = load("replay/" + key) == read(root / (key + ".json"))
        assert result[key], key
    return result


def combined():
    tables = []
    songs = {}
    for k, W in native().items():
        rows = load(k + "-decisions")
        out = [dict(w) for w in W]
        for r in rows:
            out[r["index"]][("start", "end")[r["side"]]] = r["estimate"]
        tables.append((W, out, e4.reference(track(k))))
        songs[k] = compare_words(tables[-1:])
    return dict(all=compare_words(tables), songs=songs)


def main():
    before = load("replay/words")
    after = load("ownership")
    assert load("frozen") == read(Path(__file__).with_name("selector.json"))
    states = load("boundary-review")
    assert all(not x["accepted"] for x in states["boundaries"])
    damage = load("damage")
    for split in ("dev", "evaluation"):
        for method in ("adaptive", "regression"):
            score = after[split][method]
            assert score["broken100"] == [
                sum(
                    1
                    for r in damage
                    if r["split"] == split
                    and r["method"] == method
                    and 100 in r["brokenMs"]
                    and r["side"] == side
                )
                for side in (0, 1)
            ]
        print(split, 1 - after[split]["adaptive"]["fix100"] / before[split]["native"]["fix100"])
    parity = {}
    for k in ["words", "sourceWords", "generatedTimeline", "evidence"]:
        parity[k] = (
            read(U / "final/track.json")[k] == load("final/track")[k] == load("reopen/track")[k]
        )
    for name in ["12-visor.ass", "14-text.ass"]:
        parity[name] = (
            (U / "final" / name).read_bytes()
            == (T / "final" / name).read_bytes()
            == (T / "reopen" / name).read_bytes()
        )
    parity["preview"] = (T / "final/12-visor.ass").read_bytes() == (
        T / "studio-input/Maybe One More.face.ass"
    ).read_bytes()
    assert all(parity.values())
    reels = load("reels")
    films = {**reels["clips"], **load("isolated")}
    frames = [d for clip in films.values() for d in clip["previewDifferences"].values()]
    assert all(d == [0, 0] for d in frames)
    seeks = {
        key: load(key + ".metrics")
        for key in ("old-full", "old-text", "old-static", "packaged-full", "packaged-text")
    }
    assert all(
        not f["pixels"] for k, v in seeks.items() if k.startswith("packaged") for f in v.values()
    )
    stream = load("final/streams")["streams"][0]
    render = dict(
        profile=reels["name"],
        build=load("Protoke.app/Contents/Resources/Backend/build-info"),
        stream={k: stream[k] for k in ("width", "height", "duration", "nb_frames", "r_frame_rate")},
        studio=load("final/summary"),
        reopen=load("reopen/summary"),
        parity=parity,
        rawChecks=len(frames),
        films=films,
        seek=seeks,
        artwork=load("art-check/protected-metrics"),
        portable=json.loads((T / "portable.log").read_text()),
        browser=(T / "browser.log").read_text().strip(),
    )
    assert "videos passed" in render["browser"]
    alt = load("alternatives")
    upper = {
        split + "/" + m: sum(
            r["retrospectiveUpper"] for r in alt if r["split"] == split and r["mode"] == m
        )
        for split in ["test", "hold"]
        for m in ["oracle", "shift", "missing", "native"]
    }
    extra = combined()
    print(extra["all"], len(frames))
    result = dict(
        schema="protoke.e12/1",
        retrospective=True,
        dev=DEV,
        evaluation=EVAL,
        replayed=replay(),
        selector=load("frozen"),
        automaticTiming=False,
        automaticGroups=False,
        productionChanges=["Metal atlas sampling"],
        E11Words=before,
        edges=load("replay/edges"),
        E11Groups=load("replay/groups"),
        words=after,
        adaptive=extra,
        actions=states["counts"],
        originalPairs=load("strata"),
        losses=damage,
        groups=load("groups"),
        groupFit=load("group-fit"),
        nonDeployableGroupUpper30=upper,
        initial=load("initial"),
        tails=load("tails"),
        stress=load("stress"),
        repeats=load("repeats"),
        memory=load("memory"),
        render=render,
    )
    dump("benchmark", result)


if __name__ == "__main__":
    if sys.argv[1:] == ["replay"]:
        print(replay())
    else:
        main()
