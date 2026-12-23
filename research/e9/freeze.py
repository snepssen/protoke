"""Generate a small reviewable result table and hashes, leaving large files on the SSD."""

import gzip, json, hashlib
from importlib.metadata import version
from features import OUT, CFG, dump
from scoring import quality


def load(name):
    return json.loads((OUT / (name + ".json")).read_text())


def main():
    train = load("training")
    views = load("views")
    audit = load("audit")
    tr = load("transfer")
    songs = load("songs")
    assert len(views) == 43
    with gzip.open(OUT / "maps.jsonl.gz", "rt") as f:
        n = 0
        for line in f:
            row = json.loads(line)
            for name in ("det", "direct"):
                for edges in row[name]:
                    for processed, sample, lo, hi in edges:
                        assert 0 <= lo <= sample < hi <= row["clipLength"]
                        n += 1

    def compact(row):
        return {
            k: [
                round(row[k][s], 4) if row[k][s] is not None else None
                for s in ("p", "r", "f1", "median", "p90", "miss")
            ]
            for k in ("on", "off")
        }

    stats = {}
    grid = {
        **train["test"],
        "guard": audit["guard"],
        "teacher": tr["teacher"],
        "distilled": tr["student"],
    }
    for k, data in grid.items():
        stats[k] = {
            name: {ms: compact(v) for ms, v in data[name].items()}
            for name in ("sing", "read", "digital")
        }
        stats[k]["vowelSplitsOf29"] = data["sing"]["30"]["splits"]

    def means(row):
        return [
            round(quality(row[g][a]), 4) if g in row else None
            for g, a in [("sing", "30"), ("read", "30"), ("digital", "10")]
        ]

    table = {k: [means(v["det"]), means(v["direct"])] for k, v in views.items()}
    w = {
        k: {
            q: [
                v[q][s]
                for s in ["word_fix_100", "word_fix_200", "onset_over_100", "offset_over_100"]
            ]
            for q in ["native", "E8", "lead", "separated"]
        }
        for k, v in songs.items()
        if k != "resources"
    }
    summary = dict(
        schema="protoke.e9/1",
        config=CFG,
        versions={
            s: version(s) for s in ["numpy", "scipy", "torch", "librosa", "soundfile", "pillow"]
        },
        fields=["precision", "recall", "F1", "matched median ms", "matched P90 ms", "missed"],
        scores=stats,
        viewColumns="deterministic then direct. Each row has mean F1 for sung at 30 ms, read at 30 ms and digital at 10 ms.",
        paired=table,
        mappedPeaks=n,
        wordFields=["fix100", "fix200", "onsetOver100", "offsetOver100"],
        words=w,
        oracleGroupProbe={
            k: sum(r[k] for r in audit["oracleGroups"]) for k in ["target", "proposed", "correct"]
        },
        fixtureGaps=audit["gap"],
        repeatAttack=audit["repeatedAttack_N_pred_hit"],
    )
    dump("benchmark.json", summary)
    paths = sorted(
        p
        for p in OUT.iterdir()
        if p.suffix in {".json", ".pt", ".png", ".gz"} and not p.name.startswith("first-")
    )
    (OUT / "results.sha256").write_text(
        "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in paths)
    )


if __name__ == "__main__":
    main()
