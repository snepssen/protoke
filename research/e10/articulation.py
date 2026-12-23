"""Conservative expression targets. None of these labels writes a phoneme."""

import numpy as np
from scipy.ndimage import gaussian_filter1d, maximum_filter1d
from face_shapes import Mouth, VISEMES
from face_presets import to_face
from transition import DIALS
from passages import SR, CASES, LAB
from continuity import D, save

PROFILE = to_face(DIALS)
SHAPES = dict(
    VISEMES,
    compact=Mouth(0.28, 0.37, 0.09),
    soft=Mouth(0.76, 0.25, 0.32),
    hum=Mouth(0.76, 0.03, 0.41),
    crooked=PROFILE.mouth,
)
LOOK = dict(
    hum="hum",
    whistle="compact",
    frication="ff",
    vowel="ah",
    retrigger="ee",
    nasal="mm",
    plosive="mm",
    affricate="th",
    whisper="soft",
    breath="soft",
    pause="crooked",
    uncertain="soft",
    sustained="oh",
    rounded="oo",
    yodel="ee",
    closure="mm",
    percussion="eh",
    nonlexical="eh",
    voiced="eh",
    unvoiced="th",
)
# Optional listening cues. Positions are tentative. Activity and closures
# come from the signal, while the written description supplies identity.
CUES = {
    "lab": LAB,
    "slow": [(208.72, 208.91, "frication"), (208.91, 215.86, "sustained")],
    "firework": [
        (121.80, 122.46, "frication"),
        (122.46, 123.59, "rounded"),
        (123.59, 123.72, "plosive"),
        (123.72, 124.15, "percussion"),
    ],
    "yodel": [(58.8, 63.8, "yodel")],
    "eeps": [(40, 48, "nonlexical")],
    "repeats": [(195, 205, "percussion")],
    "objections": [(196, 205, "rounded")],
}


def runs(v):
    start = 0
    for end in [*list(np.flatnonzero(v[1:] != v[:-1]) + 1), len(v)]:
        yield start, end, v[start]
        start = end


def states(name, data, hold=0.18, blend=0.032):
    t = data["t"] / SR
    step = t[1] - t[0]
    z, x, hz, level = [data[k] for k in ("z", "x", "hz", "level")]
    absolute = t + CASES[name][1]
    activity = gaussian_filter1d(level, 0.009 / step)
    voiced = gaussian_filter1d((hz > 0).astype(float), 0.024 / step) > 0.43
    noise = (z[:, 4] > 0.49) | ((x[:, 38] - x[:, 36] > -3) & ~voiced)
    active = False
    live = []
    for db, gap, f in zip(activity, z[:, 2], noise):
        if db < -48 or (gap > 0.91 and db < -36 and not f):
            active = False
        elif db > -39 and (gap < 0.65 or f or db > -29):
            active = True
        live.append(active)
    live = np.array(live)
    labels = np.where(voiced, "voiced", np.where(noise, "unvoiced", "uncertain")).astype(object)
    hinted = np.zeros(len(t), bool)
    for a, b, tag in CUES.get(name, []):
        mask = (absolute >= a) & (absolute < b)
        labels[mask] = tag
        hinted[mask] = True
    # Strong short spectral re-attacks can articulate a percussion/yodel
    # phrase. Register jumps without a matching dip keep the current shape.
    dip = maximum_filter1d(activity, round(0.09 / step)) - activity
    for sample in data["on"]:
        r = np.searchsorted(data["t"], sample)
        start = max(0, r - round(0.04 / step))
        if (
            labels[r] in ("percussion", "yodel", "rounded", "voiced", "nonlexical")
            and np.max(dip[start : r + 1]) > 5
            and live[min(len(t) - 1, r + round(0.025 / step))]
            and z[r, 5] < 0.48
        ):
            labels[start:r] = "closure"
    for i, j, flag in runs(live):
        if flag:
            continue
        if i and j < len(t) and (j - i) * step < hold:
            labels[i:j] = labels[i - 1] if (j - i) * step < 0.075 else "closure"
        else:
            labels[i:j] = "pause"
    names = np.array(list(LOOK))
    ids = np.array([list(LOOK).index(v) for v in labels])
    # Majority of local support, independent of the order of the class IDs.
    labels = names[
        np.argmax(
            np.stack(
                [
                    gaussian_filter1d((ids == q).astype(float), 0.013 / step)
                    for q in range(len(LOOK))
                ]
            ),
            axis=0,
        )
    ]
    poses = np.array([SHAPES[LOOK[v]].values() for v in labels])
    # Optional existing reliable word/phone cues, read-only on the absolute clock.
    if data.get("words"):
        from face_visemes import viseme_timeline

        for a, b, key in viseme_timeline(data["words"]):
            select = (absolute >= a) & (absolute < b) & (labels != "pause")
            poses[select] = VISEMES[key].values()
    poses = gaussian_filter1d(poses, blend / step, axis=0, mode="nearest")
    return labels, poses, hinted


def sidecar(name, data):
    tag, poses, hinted = states(name, data)
    origin = round(CASES[name][1] * SR)
    samples = data["t"] + origin
    events = []
    for i, j, v in runs(tag):
        events.append(
            dict(
                span=[
                    int(samples[i]),
                    int(samples[j]) if j < len(tag) else round(CASES[name][2] * SR),
                ],
                suggestion=str(v),
                mouth=LOOK[v],
                context=bool(hinted[i:j].any()),
                confidence="illustrative" if name == "lab" else "uncertain",
            )
        )
    expression = [
        dict(
            sample=int(samples[i]),
            pitchHz=float(data["hz"][i]) or None,
            db=float(data["level"][i]),
            continuity=float(data["z"][i, 5]),
        )
        for i in range(0, len(samples), 4)
    ]
    result = dict(
        extension="protoke.research.e10/1",
        rate=SR,
        origin=origin,
        automatic=False,
        linguistic={
            "chant": "chant.json",
            "firework": ["Fssss", "pheeeeew", "BANG"],
            "slow": ["Slooooooooow"],
        }.get(name),
        articulation=events,
        expression=expression,
        attacks=data["on"] + origin,
        releases=data["off"] + origin,
        display=None,
    )
    save(name + ".layers.json", result)
    return tag, poses


if __name__ == "__main__":
    report = {}
    for name in CASES:
        d = dict(np.load(D / (name + ".npz")))
        tag, poses = sidecar(name, d)
        rows = []
        for hold, blend in ((0.075, 0.017), (0.18, 0.032), (0.32, 0.055)):
            labels, geometry, _ = states(name, d, hold, blend)
            rows.append(
                dict(
                    hold=hold,
                    blend=blend,
                    segments=len(list(runs(labels))),
                    pauses=sum(v == "pause" for _, _, v in runs(labels)),
                    travel=float(abs(np.diff(geometry[:, 1])).sum()),
                    fastChanges=int((abs(np.diff(geometry[::13, 1])) > 0.22).sum()),
                )
            )
        report[name] = rows
    save("stability.json", report)
