"""One private source-rate feature store shared by endpoint, template and repetition tests."""

from pathlib import Path
import json, os
import numpy as np
from scipy import ndimage
from songs import native, track, infer
from continuity import Model, direct, context
from samples import read
from edges import adaptive
from studio import R, U

T = Path(os.environ["E12_DIR"])
DEV = ["01", "02", "03", "04", "05"]
EVAL = ["06", "07", "08"]


def dump(name, d):
    (T / (name + ".json")).write_text(
        json.dumps(d, default=lambda v: v.tolist(), allow_nan=False, indent=1)
    )


def load(name):
    return json.loads((T / (name + ".json")).read_text())


def features(k):
    with np.load(T / (k + ".npz")) as f:
        return dict(f)


def extract(k, m):
    a = track(k)
    paths = a["sources"]
    start, duration = a["start"], a["duration"]
    path = paths["lead"]["path"]
    t, x, p, sr = infer(path, start, duration, direct)
    assert sr == a["masterRate"]
    z = m(x, p)
    y, _ = read(path, round(sr * start), round(sr * duration))
    import soundfile as sf

    backing = paths["backing"]["path"]
    br = sf.info(backing).samplerate
    v, _ = read(backing, round(br * start), round(br * duration))

    def energy(data, rate):
        n = round(rate * 0.01)
        power = ndimage.uniform_filter1d(data.astype(float) ** 2, n)
        return 10 * np.log10(
            1e-12
            + np.maximum(
                0, power[np.rint((t / sr - start) * rate).astype(int).clip(0, len(data) - 1)]
            )
        )

    lead, back = energy(y, sr), energy(v, br)
    # Gain and tilt removal, then compare the envelope in pitch-relative harmonic coordinates.
    env = context(x)[:, 10:40].astype(float)
    for sl in (env[:, :20], env[:, 20:]):
        sl -= sl.mean(1, keepdims=True)
        ramp = np.linspace(-1, 1, sl.shape[1])
        sl -= (sl @ ramp)[:, None] * ramp / (ramp @ ramp)
        sl /= np.maximum(1, np.linalg.norm(sl, axis=1, keepdims=True))
    np.savez(
        T / (k + ".npz"),
        t=t,
        x=x,
        p=p,
        z=z,
        a=adaptive(x, p, z),
        sr=sr,
        lead=lead,
        back=back,
        env=env.astype("f"),
    )
    print(k, len(t), flush=True)


if __name__ == "__main__":
    m = Model()
    for k in DEV + EVAL:
        extract(k, m)
