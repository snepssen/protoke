"""Read a locked E13 sound export. No alignment, model fitting or inferred labels."""

import argparse
import hashlib
import json
from collections import Counter
from pathlib import Path
from statistics import median

import numpy as np
import soundfile as sf

LANES = ("lead", "backing", "master")
SOURCES = ("lead", "backing", "both", "echo", "unknown", "other")
MANIFEST = "74b82148fab665c3291104974d31c40879f5150d790d4a0847a1f78c37c25361"


def require(condition, where):
    if not condition:
        raise ValueError(f"Check {where}")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def check_export(data, clocks):
    require(data["schema"] == "protoke.sounds/1" and data["units"] == "clip samples", "schema")
    require(data["lane"] in LANES and data["current"] in clocks, "session")
    trials = data["trials"]
    require(len(trials) == len(clocks) and {t["id"] for t in trials} == set(clocks), "trial IDs")
    for t in trials:
        name = t["id"]
        rate, frames = clocks[name]
        require((t["rate"], t["frames"]) == (rate, frames), name)
        require(type(t["reviewed"]) is bool and isinstance(t["note"], str), name)

        def sample(n):
            return type(n) is int and 0 <= n <= frames

        require(sample(t["position"]), name)
        ids = set()
        for e in t["events"]:
            require(type(e["id"]) is int and e["id"] > 0 and e["id"] not in ids, name)
            ids.add(e["id"])
        require(t["events"] == sorted(t["events"], key=lambda e: (e["start"], e["id"])), name)
        d = t["draft"]
        if d is not None:
            require(d["id"] is None or (type(d["id"]) is int and d["id"] in ids), name)
        for e in t["events"] + ([] if d is None else [d]):
            tag = f"{name}/{e['id']}"
            require(e["lane"] in LANES and e["source"] in SOURCES, tag)
            require(isinstance(e["label"], str) and type(e["uncertain"]) is bool, tag)
            c = e["capture"]
            require(c["mode"] in ("pause", "tap", "end", "seek", "span"), tag)
            require(type(c["speed"]) in (int, float) and c["speed"] in (0.25, 0.5, 0.75, 1), tag)
            for s in (e, c):
                a, b = s["start"], s["end"]
                require(sample(a) and (b is None or (sample(b) and b > a)), tag)


def confirm(data, review, sha):
    require(review["sha256"] == sha, "review refers to a different export")
    pending = {t["id"] for t in data["trials"] if not t["reviewed"]}
    confirmed = set(review["confirmed"])
    require(confirmed <= pending and len(confirmed) == len(review["confirmed"]), "review IDs")
    for t in data["trials"]:
        if t["id"] in confirmed:
            require(t["draft"] is None or t["draft"] in t["events"], "unresolved edit")
            t["reviewed"] = True


def frozen(snapshot, sounds):
    manifest = snapshot / "results.sha256"
    require(digest(manifest) == MANIFEST, "E13 manifest")
    hashes = {p: h for h, p in (line.split(maxsplit=1) for line in manifest.read_text().splitlines())}
    key = snapshot / "listening-key.json"
    require(digest(key) == hashes[key.name], "listening key")
    rows = read(key)
    require(len(rows) == 63 and len({k["id"] for k in rows}) == 63, "key IDs")
    obs = sounds / "observations.js"
    require(digest(obs) == hashes["Listening/observations.js"], "spectra")
    clocks = {v["id"]: (v["rate"], v["frames"])
              for v in json.loads(obs.read_text().removeprefix("const clips="))}
    require(set(clocks) == {k["id"] for k in rows}, "spectrum IDs")
    for k in rows:
        name = k["id"]
        rate, frames = clocks[name]
        require(k["masterRate"] == rate and k["offset"] >= 0, name)
        for lane in LANES:
            path = sounds / f"{name}-{lane}.wav"
            require(digest(path) == hashes[f"Listening/{path.name}"], path)
            info = sf.info(path)
            require((info.samplerate, info.frames, info.channels) == (rate, frames, 1), path)
    return clocks, {k["id"]: k for k in rows}


def project(e, offset):
    return dict(e, masterStart=offset + e["start"],
                masterEnd=None if e["end"] is None else offset + e["end"])


def contrast(y, rate, at):
    """Cosine distance between adjacent 20 ms Hann-windowed magnitude spectra."""
    n = round(.020 * rate)
    pair = y[at-n:at+n].reshape(2, n)
    spec = np.abs(np.fft.rfft(pair * np.hanning(n)))
    norms = np.linalg.norm(spec, axis=1)
    if min(norms) == 0:
        return None
    return float(1 - np.dot(spec[0], spec[1]) / np.prod(norms))


def pairs(t, y):
    rate = t["rate"]
    events = t["events"]
    for a, b in zip(events, events[1:]):
        if any(e["lane"] != "lead" or e["source"] != "lead" or e["uncertain"]
               or not e["label"].strip() or e["end"] is None
               or (e["end"] - e["start"]) * 1000 < 80 * rate for e in (a, b)):
            continue
        if abs(b["start"] - a["end"]) * 1000 > 10 * rate:
            continue
        edge = (a["end"] + b["start"]) // 2
        times = [(e["start"] + e["end"]) // 2 for e in (a, b)]
        boundary, left, right = [contrast(y, rate, p) for p in (edge, *times)]
        if None in (boundary, left, right):
            continue
        yield dict(clip=t["id"], left=a["id"], right=b["id"], sample=edge,
                   sameText=a["label"] == b["label"], boundary=boundary,
                   interior=(left + right) / 2, delta=boundary - (left + right) / 2)


def describe(items):
    if not items:
        return dict(n=0)
    return dict(n=len(items), clips=len({p["clip"] for p in items}),
                stronger=sum(p["delta"] > 0 for p in items),
                **{k: median(p[k] for p in items) for k in ("boundary", "interior", "delta")})


def analyze(data, key, sounds):
    trials = data["trials"]
    reviewed = [t for t in trials if t["reviewed"]]
    all_events = [e for t in trials for e in t["events"]]
    events = [e for t in reviewed for e in t["events"]]
    coverage = total = 0.
    durations, overlaps, links, projected = [], [], [], []
    for t in trials:
        k, rate = key[t["id"]], t["rate"]
        projected.append(dict(clip=t["id"], song=k["source"], offset=k["offset"], rate=rate,
                              stratum=k["stratum"], reviewed=t["reviewed"], note=t["note"],
                              events=[project(e, k["offset"]) for e in t["events"]]))
        total += t["frames"] / rate
        if not t["reviewed"]:
            continue
        spans = [e for e in t["events"] if e["end"] is not None and e["label"].strip()]
        last = 0
        for i, e in enumerate(spans):
            coverage += max(0, e["end"] - max(last, e["start"])) / rate
            last = max(last, e["end"])
            durations.append((e["end"] - e["start"]) * 1000 / rate)
            for b in spans[i+1:]:
                if b["start"] >= e["end"]:
                    break
                ms = (min(e["end"], b["end"]) - b["start"]) * 1000 / rate
                overlaps.append(dict(clip=t["id"], left=e["id"], right=b["id"], ms=ms))
        y, _ = sf.read(sounds / (t["id"] + "-lead.wav"))
        links.extend(pairs(t, y))
    songs = sorted({k["source"] for k in key.values()})
    summary = dict(
        trials=len(trials), reviewed=len(reviewed), saved=len(all_events), reviewedEvents=len(events),
        identicalDrafts=[t["id"] for t in trials if t["draft"] in t["events"]],
        distinctDrafts=[t["id"] for t in trials if t["draft"] is not None and t["draft"] not in t["events"]],
        labeledSpans=len(durations), points=sum(e["end"] is None for e in events),
        coveredSeconds=coverage, totalSeconds=total, medianMs=median(durations) if durations else None,
        uncertain=sum(e["uncertain"] for e in events), source=Counter(e["source"] for e in events),
        lanes=Counter(e["lane"] for e in events), speeds=Counter(e["capture"]["speed"] for e in events),
        retimed=sum(any(e[f] != e["capture"][f] for f in ("start", "end")) for e in events),
        overlapPairs=len(overlaps), overlapAtLeast30ms=[o for o in overlaps if o["ms"] >= 30],
        spectral=describe(links), identicalText=describe([p for p in links if p["sameText"]]),
        differentText=describe([p for p in links if not p["sameText"]]),
        byRecording=[describe([p for p in links if key[p["clip"]]["source"] == song]) for song in songs])
    return {"summary": summary, "master": projected, "contrasts": links, "overlaps": overlaps}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for field in ("export", "review", "snapshot", "sounds", "output"):
        parser.add_argument(field, type=Path)
    args = parser.parse_args()
    clocks, key = frozen(args.snapshot, args.sounds)
    sha = digest(args.export)
    data, review = read(args.export), read(args.review)
    check_export(data, clocks)
    confirm(data, review, sha)
    result = analyze(data, key, args.sounds)
    result["summary"].update(exportSHA256=sha, reviewSHA256=digest(args.review),
                             confirmed=review["confirmed"], manifestSHA256=MANIFEST)
    result["reviewed"] = data
    args.output.mkdir(mode=0o700, exist_ok=False)
    for name, value in result.items():
        (args.output / (name + ".json")).write_text(
            json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n")
    print(json.dumps(result["summary"], indent=2))


if __name__ == "__main__":
    main()
