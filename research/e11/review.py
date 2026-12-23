"""Generate a self-contained offline review page with local paired media."""

import json, re, time, resource
import numpy as np
from pathlib import Path
import soundfile as sf
from scipy.signal import stft
from studio import U, R, profile, save
from pairs import FULL, load
import performance_evidence as evidence
import face_visemes, face_presets, face_render, lyrics_engine


def movement(path):
    cues = []
    for row in path.read_text().splitlines():
        if not row.startswith("Dialogue:"):
            continue
        a, b = map(lyrics_engine._parse_clock, row.split(",", 3)[1:3])
        tags = row[:300]
        x, y, u, v = map(float, re.search(r"\\move\(([^)]+)\)", tags)[1].split(","))
        value = int(re.search(r"\\1a&H(..)&", tags)[1], 16)
        cues.append((a, b, x, y, u, v, 1 - value / 255))
    return cues


def acoustic_pixels(file, start, length):
    sr = sf.info(file).samplerate
    v = sf.read(
        file, start=round(sr * start), frames=round(sr * length), always_2d=True, dtype="float32"
    )[0].mean(axis=1)
    n = round(0.032 * sr)
    f, t, X = stft(v, sr, nperseg=n, noverlap=n - round(0.02 * sr))
    # Display only, never fed into the timing controller.
    energy = 20 * np.log10(abs(X) + 1e-8)
    bins = np.geomspace(60, 8400, 70)
    index = np.searchsorted(f, bins)
    a = np.stack([energy[i : max(i + 1, j)].max(0) for i, j in zip(index, index[1:])])
    return np.clip((a - max(-40.0, np.max(a)) + 70) * 255 / 70, 0, 255).astype("uint8").tolist()


def evaluate(meta, track, voice, cues, words, start, back=None):
    rest = face_presets.to_face(profile()[1]).mouth
    keys = face_visemes.mouth_keyframes(words, track, resting_mouth=rest)
    ch = track.timeline["channels"]
    data = []
    j = 0
    n = round(meta["seconds"] * 100)
    for i in range(n):
        t = start + i / 100
        k = max(0, min(track._index(t), len(track.times) - 1))
        m = face_visemes.mouth_at(keys, round(t * 24) / 24)[0] if keys else rest
        while j < len(cues) - 1 and cues[j][1] <= t:
            j += 1
        a, b, x, y, u, v, l = cues[j]
        p = (t - a) / (b - a)
        data.append(
            [
                round(ch["f0"][k]),
                round(ch["voicing"][k], 2),
                round(track.activity[k], 2),
                round(track.attack[k], 2),
                round(track.release[k], 2),
                round(m.aperture, 3),
                round(m.skew, 3),
                round(l, 3),
                round(x + (u - x) * p - 960, 1),
                round(y + (v - y) * p - (0.34 if meta["key"] == "01" else 0.46) * 1080, 1),
                track.classes[k],
                round(back.strength_at(t), 2) if back else 0,
                round(track.continuity[k], 2),
            ]
        )
    a = meta["originSample"] / meta["masterRate"]
    meta.update(
        grid=data,
        spectrum=acoustic_pixels(voice, start, meta["seconds"]),
        words=[
            [
                w["text"],
                round(w["start"] - start, 4),
                round(w["end"] - start, 4),
                w.get("presentation", "word"),
            ]
            for w in words
            if w["start"] < start + meta["seconds"] and w["end"] > start
        ],
        events=[
            [
                round(e["start"] - start, 4),
                round(e["end"] - start, 4),
                round(e["detectionConfidence"], 3),
                e["boundaryUncertainty"],
            ]
            for e in track.timeline["events"]
            if e["start"] < start + meta["seconds"] and e["end"] > start
        ],
    )
    print(
        meta["id"],
        len(meta["events"]),
        "rest",
        sum(r[5:7] == [0, 0.42] for r in data),
        "active",
        sum(r[2] > 0.35 for r in data),
        "of",
        n,
    )
    return meta


def main():
    out = {}
    import acoustic_performance as p
    import track_assets, hashlib

    song = load(U / "final/track.json")
    master = U / "studio-input/Maybe One More.wav"
    voice = master.with_name(master.stem + "_(Vocals).wav")
    plain = [
        dict(text=r["text"], start=float(r["start"]), end=float(r["end"]))
        for r in lyrics_engine.load_words(song["rawTranscript"])
    ]
    text = "\n".join(
        track_assets.clean_reference_lines(
            track_assets.parse_track_lyrics(str(master.with_suffix(".md")))["lines"]
        )
    )
    cli = U / "final/Protoke.app/Contents/MacOS/protokealign"
    digest = hashlib.sha256(
        json.dumps(
            [
                p.VERSION,
                p.REVISION,
                p._identity(master),
                p._identity(voice),
                plain,
                text,
                p._identity(cli),
            ],
            sort_keys=True,
        ).encode()
    ).hexdigest()
    cache = R / "cache/recognition/performance" / (digest + ".json")
    doc = load(cache)
    assert len(doc["events"]) == song["evidence"]["events"]
    t = time.monotonic()
    track = evidence.Evidence(doc, song["evidence"]["sources"])
    seconds = time.monotonic() - t
    words = song["words"]
    view = track.document(
        song["sourceWords"] or words,
        master.with_suffix(".md").read_text(),
        lyrics_engine.load_words(song["rawTranscript"]),
        words,
    )
    save(U / "timeline.json", view)
    rest = face_presets.to_face(profile()[1]).mouth
    shape = face_render.mouth_outline(rest)[0]
    save(
        U / "projection.json",
        dict(
            seconds=seconds,
            cache=cache.name,
            bytes=cache.stat().st_size,
            derivedBytes=(U / "timeline.json").stat().st_size,
            legacyCost=doc["cost"],
            rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
            screenLeft=min(shape),
            screenRight=max(shape),
        ),
    )
    cues = movement(U / "final/12-visor.ass")
    for key, (a, b) in FULL.items():
        meta = dict(
            id=key,
            key="01",
            masterRate=track.rate,
            originSample=round(a * track.rate),
            seconds=b - a,
            source="Full Studio export",
        )
        out[key] = evaluate(meta, track, voice, cues, words, a)
    for path in sorted(U.glob("*.clip.json")):
        meta = load(path)
        key = meta["id"]
        tr = evidence.project(load(U / (key + ".v2.json")), True)
        back = (
            evidence.project(load(U / "overlap.backing.v2.json"), True)
            if key == "overlap"
            else None
        )
        out[key] = evaluate(
            meta,
            tr,
            U / (key + ".lead.wav"),
            movement(U / (key + "-after.ass")),
            meta["words"],
            0,
            back,
        )
    bundle = dict(
        clips=out,
        links=load(U / "links.json"),
        edits={k: q["edits"] for k, q in load(U / "proposals.json").items()},
    )
    page = (
        Path("review.html")
        .read_text()
        .replace(
            "/*PAYLOAD*/",
            json.dumps(bundle, separators=(",", ":"), allow_nan=False).replace("<", r"\u003c"),
        )
    )
    (U / "Review.html").write_text(page)


if __name__ == "__main__":
    main()
