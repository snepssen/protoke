"""A separate continuity posterior. The E9 weights and five outputs stay immutable."""

import os, json, time, resource, sys
from pathlib import Path
import numpy as np
import soundfile as sf
from scipy.ndimage import uniform_filter1d
import torch
from torch import nn
from features import ROOT, measure, adjacent
from samples import corpus, fixtures, Clip, VOWELS, PAUSE, read, bed_signal
from scoring import detect, match, score, quality, metrics
from model import Predictor, labels
from alignment import protect

D = Path(os.environ["E10_DIR"])
C = json.loads(Path(__file__).with_name("config.json").read_text())
BASE = ROOT / "benchmarks/2026-12-16-e9"
direct = Predictor(BASE / "direct.pt")
det = json.loads((BASE / "training.json").read_text())["thresholds"][0]


def save(name, obj):
    (D / name).write_text(json.dumps(obj, default=lambda v: v.tolist(), allow_nan=False, indent=1))


def extra(name):
    f = D / "input" / name
    sr = sf.info(f.with_suffix(".wav")).samplerate
    rows = [
        (round(float(a) * sr), round(float(b) * sr), p)
        for a, b, p in (
            s.split()[:3] for s in f.with_suffix(".txt").read_text().splitlines() if s.strip()
        )
        if float(b) > float(a)
    ]
    for sec in range(0, C["seconds"], 5):
        start = sr * sec
        x, _ = read(f.with_suffix(".wav"), start, sr * 5)
        if len(x) < sr * 5:
            break
        yield Clip(
            f"{name}:{sec}",
            "sing",
            x,
            sr,
            [(a - start, b - start, p) for a, b, p in rows if a < start + len(x) and b > start],
        )


def inputs(split):
    if split != "hold":
        yield from corpus(split)
        for c in fixtures(split):
            yield c
            if c.name == "warble":
                yield Clip("distortedWarble", "sustain", np.tanh(9 * c.x), c.sr, c.events)
                yield Clip(
                    "leakingWarble",
                    "sustain",
                    c.x + 0.45 * bed_signal(len(c.x), c.sr, C["seed"]),
                    c.sr,
                    c.events,
                )
    for name in C.get({"train": "newTrain", "dev": "newDev"}.get(split, split), []):
        yield from extra(name)


def context(x):
    v, hz = x[:, -4], x[:, -3] * 500
    m = x[:, 40:60] - x[:, 30:31]
    # Sample the log envelope at integer multiples of the instantaneous fundamental.
    u = (np.log1p(hz[:, None] * np.arange(1, 11) / 700) * 21 / np.log1p(10000 / 700) - 1).clip(
        0, 18.999
    )
    i = u.astype(int)
    a = np.take_along_axis(m, i, 1)
    harmonics = (a + (u - i) * (np.take_along_axis(m, i + 1, 1) - a)) * v[:, None]
    env = x[:, 30]
    cols = [x[:, 30:40], m, harmonics, x[:, -4:]]
    for lag in (8, 20, 40):

        def delta(z):
            return adjacent(z, lag) - adjacent(z, -lag)

        cols.extend(
            [
                uniform_filter1d(v, 2 * lag + 1),
                np.std(delta(m), 1),
                np.std(delta(harmonics), 1),
                delta(np.log2(hz.clip(55))) * adjacent(v, lag) * adjacent(v, -lag),
                delta(env),
                np.minimum(adjacent(env, -lag), adjacent(env, lag)) - env,
            ]
        )
    ac = env - uniform_filter1d(env, 101)
    for lag in (50, 67, 80, 100):
        cols.append(uniform_filter1d(ac * adjacent(ac, lag), 101))
    return np.column_stack(cols).astype("f")


def network(d):
    layers = []
    for dilation in (1, 3, 9, 16, 1):
        layers.extend([nn.Conv1d(d, 24, 5, dilation=dilation, padding=2 * dilation), nn.SiLU()])
        d = 24
    return nn.Sequential(*layers, nn.Conv1d(24, 3, 1))


def fit():
    torch.manual_seed(C["seed"])
    xs, ys, ws = [], [], []
    for c in inputs("train"):
        t, x, _ = measure(c.x, c.sr)
        z = context(x)
        y = labels(c, t)[:, :3].copy()
        y[:, 2] = 0
        w = np.ones_like(y)
        for a, b, p in c.events:
            if p in PAUSE:
                continue
            mask = (t >= a + 0.035 * c.sr) & (t <= b - 0.035 * c.sr)
            y[mask, 2] = 1
            if p in VOWELS and b - a >= 0.35 * c.sr:
                w[mask, :2] = C["penalty"]
        for k in range(0, len(t), 500):
            for src, dst in [(z, xs), (y, ys), (w, ws)]:
                block = src[k : k + 500]
                dst.append(np.pad(block, ((0, 500 - len(block)), (0, 0))))
    X, Y, W = [torch.tensor(np.stack(r)) for r in (xs, ys, ws)]
    real = X[W[:, :, 0] > 0]
    mu, sd = real.mean(0), real.std(0).clamp(min=0.01)
    X = ((X - mu) / sd).clamp(-5, 5).transpose(1, 2)
    net = network(len(mu))
    opt = torch.optim.AdamW(net.parameters(), lr=0.002)
    for _ in range(C["epochCount"]):
        for idx in torch.randperm(len(X)).split(16):
            raw = net(X[idx]).transpose(1, 2)
            loss = nn.functional.binary_cross_entropy_with_logits(
                raw, Y[idx], weight=W[idx], pos_weight=torch.tensor([5, 5, 1.0])
            )
            opt.zero_grad()
            loss.backward()
            opt.step()
    torch.save(dict(mu=mu, sd=sd, state=net.state_dict()), D / "continuity.pt")


class Model:
    def __init__(self):
        a = torch.load(D / "continuity.pt", weights_only=True)
        self.mu, self.sd = a["mu"], a["sd"]
        self.net = network(len(self.mu))
        self.net.load_state_dict(a["state"])
        self.net.eval()

    @torch.no_grad()
    def __call__(self, x, p):
        z = ((torch.tensor(context(x)) - self.mu) / self.sd).clamp(-5, 5)
        u = self.net(z.T[None])[0].T.sigmoid().numpy()
        return np.column_stack(
            [(0.85 * p[:, :2] + 0.15 * u[:, :2]) * (1 - 0.65 * u[:, 2:]), p[:, 2:], u[:, 2]]
        )


def events(split, model):
    for c in inputs(split):
        t, x, s = measure(c.x, c.sr)
        p = direct(x)
        yield (
            c,
            t,
            dict(E9=p[:, :2], det=s, guard=protect(t, x, p, s, det, c.sr), E10=model(x, p)[:, :2]),
        )


def pilot():
    start = time.monotonic()
    fit()
    m = Model()
    rows = [(c, t, z) for c, t, z in events("dev", m) if c.group == "sing"]

    def trial(h, key="E10"):
        s = score([(c, detect(c, t, z[key], h)) for c, t, z in rows], 30)
        return dict(
            h=h,
            f=quality(s),
            split=s["splits"],
            n=s["vowels"],
            objective=quality(s) - 0.3 * s["splitRate"],
        )

    trials = list(map(trial, C["thresholds"]))
    save(
        "dev.json",
        dict(
            selected=max(trials, key=lambda r: r["objective"]),
            E9=trial(direct.h, "E9"),
            trials=trials,
            seconds=time.monotonic() - start,
        ),
    )


def detailed(rows):
    out = metrics(rows)
    voiced = VOWELS | set("m n ng w l r y".split())
    for ms, s in out.items():
        n = hits = stops = closures = both = gaps = diph = bad = 0
        for c, p in rows:
            tol = c.sr * int(ms) / 1000
            found = []
            for e, ref in zip(p, c.edges()):
                _, j = match(e, ref, tol)
                found.append(set(ref[j]))
            for a, b, g in c.events:
                if g in "p t k b d g".split() and a in c.edges()[0]:
                    stops += 1
                    closures += int(a in found[0])
                if g in "ay aw oy ow ey".split() and min(len(c.x), b) - max(a, 0) >= 0.35 * c.sr:
                    diph += 1
                    bad += int(
                        any(np.any((e > a + 0.05 * c.sr) & (e < b - 0.05 * c.sr)) for e in p)
                    )
            for (_, b, g), (a, _, h) in zip(c.events, c.events[1:]):
                if g in voiced and h in voiced and abs(a - b) <= 1 and a in c.edges()[0]:
                    n += 1
                    hits += int(a in found[0] or b in found[1])
                if c.group == "digital" and a > b:
                    gaps += 1
                    both += int(a in found[0] and b in found[1])
        s.update(
            voicedJunctions=n,
            merged=n - hits,
            stopOnsets=stops,
            stopHits=closures,
            gaps=gaps,
            gapPairs=both,
            diphthongs=diph,
            diphthongSplits=bad,
        )
    return out


def evaluate():
    m = Model()
    h = json.loads((D / "dev.json").read_text())["selected"]["h"]
    r = {}
    for split in ("test", "hold"):
        groups = {}
        start = time.monotonic()
        seconds = 0
        for c, t, z in events(split, m):
            seconds += len(c.x) / c.sr
            for key, threshold in dict(E9=direct.h, det=det, guard=direct.h, E10=h).items():
                pair = detect(c, t, z[key], threshold)
                for g in [
                    c.group,
                    c.name.rsplit("-", 1)[-1] if c.group == "digital" else c.name.split(":")[0],
                ]:
                    groups.setdefault(g, {}).setdefault(key, []).append((c, pair))
        r[split] = dict(
            seconds=time.monotonic() - start,
            audio=seconds,
            groups={g: {k: detailed(v) for k, v in values.items()} for g, values in groups.items()},
        )
    x = measure(c.x, c.sr)[1]
    times = []
    for fn in (lambda: direct(x), lambda: m(x, direct(x))):
        start = time.monotonic()
        for _ in range(30):
            fn()
        times.append((time.monotonic() - start) / 30)
    r.update(
        rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
        secondsPer5=times,
        parameters=[sum(p.numel() for p in a.net.parameters()) for a in (direct, m)],
        bytes=[f.stat().st_size for f in (BASE / "direct.pt", D / "continuity.pt")],
    )
    save("continuity.json", r)


if __name__ == "__main__":
    {"pilot": pilot, "evaluate": evaluate}[sys.argv[1]]()
