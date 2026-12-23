"""CPU-only, symmetric temporal convolution. No transcript, duration schedule or song ID input."""

import time, resource
import numpy as np
import torch
from torch import nn
from features import CFG, OUT, dump, measure, peaks
from samples import clips, PAUSE, FRIC
from scoring import evaluate, tune
from views import observations

torch.set_num_threads(2)
HEADS = ["on", "off", "pause", "repeat", "frication"]


def network(d):
    layers = []
    for dilation in [1, 2, 4, 8, 1]:
        layers.extend([nn.Conv1d(d, 32, 5, padding=dilation * 2, dilation=dilation), nn.SiLU()])
        d = 32
    return nn.Sequential(*layers, nn.Conv1d(32, len(HEADS), 1))


def labels(c, t):
    y = np.zeros((len(t), len(HEADS)), dtype="f")
    y[:, 2] = 1
    radius = 0.005 if c.group == "digital" else 0.012
    for a, b, p in c.events:
        if p in PAUSE:
            continue
        interior = (t >= a) & (t < b)
        y[interior, 2] = 0
        y[interior, 4] = float(p in FRIC)
        for k, pos in enumerate((a, b)):
            g = np.exp(-0.5 * ((t - pos) / (c.sr * radius)) ** 2)
            y[:, k] = np.maximum(y[:, k], g)
            if p == "repeat" and k == 0:
                y[:, 3] = np.maximum(y[:, 3], g)
    return y


class Predictor:
    def __init__(self, path):
        data = torch.load(path, weights_only=True, map_location="cpu")
        self.mu, self.sd = data["mu"], data["sd"]
        self.net = network(len(self.mu))
        self.net.load_state_dict(data["state"])
        self.net.eval()
        self.h = data["threshold"]

    @torch.no_grad()
    def __call__(self, x):
        a = (torch.tensor(x) - self.mu) / self.sd
        return self.net(a.T[None].clamp(-5, 5))[0].T.sigmoid().numpy()


def fit(dataset, dev, weights, name):
    torch.manual_seed(CFG["seed"])
    all_x = torch.tensor(np.concatenate([x for c, t, x, s in dataset]))
    mu, sd = all_x.mean(0), all_x.std(0).clamp(min=0.01)
    net = network(len(mu))
    opt = torch.optim.AdamW(net.parameters(), lr=0.002)
    X = []
    Y = []
    W = []
    for (c, t, x, s), w in zip(dataset, weights):
        y = labels(c, t)
        if c.group == "digital":
            w[:, 4] = 0  # no phone ground truth inside a crop
        if c.group == "sing":
            w[:, 3] = 0  # unknown repetition labels
        for start in range(0, len(t), 400):
            j = slice(start, start + 400)

            def pad(v):
                return np.pad(v[j], ((0, 400 - len(v[j])), (0, 0)))

            X.append(pad(x))
            Y.append(pad(y))
            W.append(pad(w))
    X = ((torch.tensor(np.stack(X)) - mu) / sd).clamp(-5, 5).transpose(1, 2)
    Y = torch.tensor(np.stack(Y))
    W = torch.tensor(np.stack(W)) * torch.tensor([1, 1, 0.25, 0.35, 0.3])
    pos = torch.tensor([5, 5, 1.5, 20, 3])
    for epoch in range(CFG["epochs"]):
        for idx in torch.randperm(len(X)).split(16):
            raw = net(X[idx]).transpose(1, 2)
            loss = nn.functional.binary_cross_entropy_with_logits(
                raw, Y[idx], weight=W[idx], pos_weight=pos
            )
            opt.zero_grad()
            loss.backward()
            opt.step()
    data = dict(mu=mu, sd=sd, state=net.state_dict(), threshold=0.5)
    path = OUT / (name + ".pt")
    torch.save(data, path)
    pred = Predictor(path)
    h = tune([(c, t, pred(x)[:, :2]) for c, t, x, s in dev], np.arange(0.15, 0.86, 0.05))
    torch.save(dict(data, threshold=h), path)
    return Predictor(path)


def corroborate(train, pred):
    """Extra weight only for independent training annotations near agreeing local maxima.
    No extra audio or model-output channels in student input.
    """
    weights = []
    counts = {}
    for c, t, x, s in train:
        weight = np.ones((len(t), len(HEADS)), dtype="f")
        weights.append(weight)
        if c.group == "sustain":
            continue

        def positions(v, clock):
            return [clock[i] for i in peaks(pred(v)[:, :2], pred.h, t[1] / c.sr)]

        evidence = [positions(x, t)]
        for method in ["resample", "short", "wsola"]:
            _, z, _, clock, _ = observations(c, method, 2, "filter")
            evidence.append(positions(z, clock))
        tol = c.sr * (0.01 if c.group == "digital" else 0.03)
        for k, edges in enumerate(c.edges()):
            for p in edges:
                votes = [bool(np.any(abs(r[k] - p) <= tol)) for r in evidence]
                valid = votes[0] and sum(votes[1:]) >= 2
                n = counts.setdefault(c.group, [0, 0])
                n[0] += int(valid)
                n[1] += 1
                if valid:
                    weight[abs(t - p) < tol, k] = 1.75
    return weights, counts


def main():
    start = time.monotonic()

    def build(split):
        return [(c, *measure(c.x, c.sr)) for c in clips(split)]

    train, dev = build("train"), build("dev")

    def blank():
        return [np.ones((len(t), len(HEADS)), dtype="f") for c, t, x, s in train]

    direct = fit(train, dev, blank(), "direct")
    print("direct", direct.h, time.monotonic() - start, flush=True)
    weights, n = corroborate(train, direct)
    student = fit(train, dev, weights, "student")
    print("student", student.h, n, time.monotonic() - start, flush=True)
    h = tune([(c, t, s) for c, t, x, s in dev], np.arange(0.75, 13, 0.5))
    result = dict(
        teacher=n,
        thresholds=[h, direct.h, student.h],
        parameters=sum(p.numel() for p in direct.net.parameters()),
    )
    for split, rows in [("dev", dev), ("test", build("test"))]:
        result[split] = {"det": evaluate([(c, t, s) for c, t, x, s in rows], h)}
        for name, p in [("direct", direct), ("student", student)]:
            result[split][name] = evaluate([(c, t, p(x)[:, :2]) for c, t, x, s in rows], p.h)
    result.update(
        seconds=time.monotonic() - start, rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    )
    dump("training.json", result)


if __name__ == "__main__":
    main()
