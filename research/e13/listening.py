"""Audio-only sampling for a future independent human exercise. Never import alignment code."""

import os, json, base64, io, random
from pathlib import Path
import numpy as np
from PIL import Image
from scipy import signal
import soundfile as sf
from features import spectrum
from samples import read

R = Path(os.environ["PROTOKE_RESEARCH_ROOT"])
V = Path(os.environ["E13_DIR"])
OUT = V / "Listening"
ROLES = ["master", "lead", "backing"]
POOL = [
    "07 Little oddball",
    "10 Always",
    "Burning Back Alive",
    "Down The Wire",
    "Say It While It's Warm",
    "Something about love",
    "Sooner Than You Think",
]


def scores(y, v, sr):
    n = round(0.01 * sr)

    def energy(x):
        return np.sqrt((x.reshape(-1, n) ** 2).mean(1) + 1e-12)

    l = energy(y)
    b = energy(v)
    low = energy(signal.sosfilt(signal.butter(3, 1100, fs=sr, output="sos"), y))
    high = energy(signal.sosfilt(signal.butter(3, 4500, fs=sr, btype="high", output="sos"), y))
    level = np.quantile(l, 0.9)
    a = l / (level + 1e-6)
    active = a > 0.12
    if level < 0.003 or active.sum() < 65:
        return None
    h = high / (level + 0.0001)
    d = low / (level + 0.0001)
    change = np.abs(np.diff(np.log(a + 0.04)))

    def sim(u, w):
        return np.dot(u, w) / (np.linalg.norm(u) * np.linalg.norm(w) + 1e-8)

    def rhythm(z):
        return max(sim(z[:-i], z[i:]) for i in range(10, 61, 2))

    return dict(
        contact=np.mean(active) * np.quantile(change, 0.8),
        overlapNoise=np.mean((h > 0.09) & (d > 0.17)),
        softTail=np.mean((h > 0.008) & (a < 0.18) & (a > 0.025)),
        weakEntry=np.mean((a[:-7] < 0.15) & (a[7:] > 0.22) & (a[7:] < 0.60)),
        reduction=np.sum((a[1:-1] > 0.11) & (a[:-2] < 0.11)),
        sustain=active.mean() / (0.1 + change.mean()),
        repeats=rhythm(change - change.mean()),
        delay=max(sim(l[:-i], b[i:]) for i in range(9, 53, 2)) - sim(l, b),
        backing=np.mean((b > level * 0.16) & active),
    )


def picture(y, sr):
    centers = np.floor(np.arange(960) * len(y) / 960).astype(int)
    tiles = []
    for ms, cap in [(5.5, 12000), (44, 3000)]:
        f, p = spectrum(y, sr, ms, centers)
        q = p[:, np.searchsorted(f, np.linspace(cap, 0, 124))].T
        tiles.append(np.clip((10 * np.log10(q + 1e-12) + 95) * 3, 0, 255).astype("uint8"))
    raw = io.BytesIO()
    Image.fromarray(np.vstack(tiles)).save(raw, format="PNG")
    return base64.b64encode(raw.getvalue()).decode()


def main():
    OUT.mkdir(exist_ok=True)
    songs = json.loads((R / "corpora/suno-sources.json").read_text())["songs"]
    chosen = []
    rng = random.Random(1313)
    for song in songs:
        if song["song"] not in POOL:
            continue
        master = song["master"]
        lead = song["sources"]["Vocals"]
        back = song["sources"]["Backing Vocals"]
        assert len(song["stemToMaster"]) == 1 and song["stemToMaster"][0]["masterOffset"] == 0
        assert lead["sampleRate"] == back["sampleRate"] == 48000
        clips = []
        for start in range(4, int(master["frames"] / master["sampleRate"]) - 4, 4):
            data = [read(d["path"], 48000 * start, 115200)[0] for d in (lead, back)]
            q = scores(*data, 48000)
            if q:
                clips.append((start, q))
        assert len(clips) >= 9
        order = list(clips[0][1])
        rng.shuffle(order)
        for group in order:
            pick = max(clips, key=lambda pair: pair[1][group])
            clips.remove(pick)
            chosen.append((song["song"], group, pick[0], [master, lead, back]))
    assert len(chosen) == 63
    rng.shuffle(chosen)
    key = []
    items = []
    for i, (name, group, start, paths) in enumerate(chosen):
        label = f"T{i + 1:02d}"
        rate = paths[0]["sampleRate"]
        row = dict(id=label, rate=rate, frames=round(2.4 * rate), images={})
        for d, role in zip(paths, ROLES):
            sr = d["sampleRate"]
            y, _ = read(d["path"], start * sr, round(2.4 * sr))
            assert len(y) == round(2.4 * sr)
            if sr != rate:
                y = signal.resample_poly(y, rate, sr)
            assert len(y) == row["frames"]
            sf.write(OUT / (label + "-" + role + ".wav"), y, rate, subtype="PCM_24")
            row["images"][role] = picture(y, rate)
        items.append(row)
        key.append(
            dict(
                id=label,
                source=name,
                stratum=group,
                offset=start * rate,
                masterRate=rate,
                sourceHashes=[d["sha256"] for d in paths],
            )
        )
    (V / "listening-key.json").write_text(json.dumps(key, indent=1))
    (OUT / "observations.js").write_text("const clips=" + json.dumps(items, separators=(",", ":")))
    print(len(items), "trials prepared")


if __name__ == "__main__":
    main()
