"""Generate spelling-independent evidence for the original karaoke excerpts."""
from pathlib import Path
import resource
import sys
import tempfile
import time
import numpy as np
from attributes import FAMILIES, activate, centre, choose, detector, exemplars
from continuity import context, det
from ownership import (Evidence, candidates, interval_features, selector)
from repair import ReleaseClip, model_fit, freeze_pool, apply
from sound_inputs import R, W, read, save
from sound_learn import detect_new, edge_data, frame_features, link, train
from states import cuts, fit, infer, load_rows, make_row, shift
from features import peaks

E17 = R / 'runs/e17'
E16 = R / 'runs/e16'
TRACKS = [f'{i:02}' for i in range(1, 9)]


class TrackEvidence(Evidence):
    def proximity(self, positions):
        if not len(positions):
            return np.zeros(len(self.t))
        positions = np.sort(positions)
        idx = positions.searchsorted(self.t)
        left = positions[np.maximum(0, idx-1)]
        right = positions[np.minimum(len(positions)-1, idx)]
        distance = np.minimum(abs(self.t-left), abs(self.t-right))
        return np.maximum(0, 1 - distance / (.020 * self.rate))


def spectral(x):
    # Reconstruct the frozen frame-domain E9 novelty channels from its cached features.
    combined = []
    for offset in (0, 30, 60):
        level = x[:, offset]
        up, down, shape = (x[:, offset + i] for i in (2, 3, 5))
        gate = np.clip((np.maximum(shift(level, 2), shift(level, -2)) + 56) / 20, 0, 1)
        combined.append(np.c_[.60*up + .15*down + .50*shape,
                              .60*down + .15*up + .50*shape] * gate[:, None])
    return np.mean(combined, axis=0)


class Models:
    def __init__(self):
        rows = load_rows()
        old = read(W / 'acoustic.json')
        training, repairs = [], []
        for k, row in rows.items():
            with np.load(W / f'{k}.npz') as raw:
                matrix = frame_features(raw)
            ix, y = edge_data(row, row['events'])
            training.append(dict(f=matrix, ix=ix, y=y))
            repairs.append((ReleaseClip(W / f'{k}.npz'), old[k]['edges'], row['events']))
        self.on_off = train(training)[1]
        self.repair = model_fit(repairs)
        self.state = fit(list(rows.values()), False)
        self.family = detector(list(exemplars(rows)))
        self.ownership = [v['models'] for v in read(E17 / 'models.json').values()]

    def predict(self, axis, x):
        probabilities = []
        for fold in self.ownership:
            m = fold[axis]
            z = ((x - m['mean']) / m['scale']) @ m['weights'] + m['intercept']
            probabilities.append(1 / (1 + np.exp(-z.clip(-60, 60))))
        return np.mean(probabilities, axis=0)


def analyse(row, model, release_clip=None):
    sr, t, x = row['sr'], row['t'], row['x']
    row['s'] = spectral(x)
    row['c'] = context(x)
    learned = detect_new(model.on_off, frame_features(row)[1], row)
    ons, offs = learned
    spec = [t[idx].tolist() for idx in peaks(row['s'], det, (t[1]-t[0])/sr)]
    if release_clip is not None:
        clip = release_clip
        old = list(link(learned, sr))
        greedy, _, options, _, _ = freeze_pool(clip, model.repair, ons, offs, spec[1], old, [])
        repaired, _ = apply(ons, greedy, options, edit_existing=False, keep_budget=False)
        base = [(v['start'], v['end']) for v in repaired]
    else:
        base = [(u['start'], u['end']) for u in link(learned, sr) if u['end'] is not None]
    coherence, change = infer(row, model.state, False)
    peaks_state = cuts(row, change, 68)
    anchors = t[peaks_state[change[peaks_state] >= .32]].tolist()
    e = TrackEvidence(row, dict(coherence=coherence, state=change), learned, base,
                      list(zip(anchors, anchors[1:])), spec)
    curves = np.column_stack([model.predict(i, e.features) for i in range(2)])
    pool, _, restarts = candidates(e, curves)
    spans = list(pool)
    if spans:
        scores = model.predict(2, np.stack([interval_features(e, span, pool[span], curves) for span in spans]))
        ranked = dict(sorted(zip(spans, scores), key=lambda v: (-v[1], v[0])))
    else:
        ranked = {}
    selected, _ = selector(e, ranked, base, 0, .50, 'add')
    chosen = set(selected)
    family = activate(model.family, row)
    occurrences = []
    for i, span in enumerate(sorted(pool), 1):
        a,b = span
        probs = family[centre(row, a, b)].mean(0)
        occurrences.append(dict(id=i, start=a, end=b, score=ranked[span],
            sound=dict(coarse=choose(probs), probability=dict(zip(FAMILIES, probs))),
            sources=sorted(pool[span]), selected=span in chosen))
    base_unit_edges = set(ons) - {a for a, _ in base}
    releases = set(offs) - {b for _, b in base}
    return dict(candidates=occurrences, regions=e.regions, restartSamples=restarts,
                openStarts=sorted(base_unit_edges), openReleases=sorted(releases),
                rate=sr, frames=row['frames']), dict(samples=t, coherence=coherence, state=change,
                    curves=curves, pitch=x[:, -3]*500, voiced=x[:, -4], scores=family, restart=e.restart)


def main(out):
    start = time.perf_counter()
    model = Models()
    train_seconds = time.perf_counter() - start
    inference = {}
    for key in TRACKS:
        tick = time.perf_counter()
        with np.load(R / 'runs/e12' / f'{key}.npz') as source:
            x, t, p, z, a, rate = [source[k] for k in ('x', 't', 'p', 'z', 'a', 'sr')]
        sr, master = int(rate), int(t[0])
        t = t - master
        frames = int(t[-1] + t[1])
        row = make_row(dict(x=x, t=t, p=p, z=z, a=a, sr=sr, frames=frames))
        with tempfile.TemporaryDirectory(dir=out) as folder:
            f = Path(folder) / 'source.npz'
            np.savez(f, x=x,t=t,p=p,z=z,a=a,s=spectral(x),sr=sr,frames=frames)
            value, features = analyse(row, model, ReleaseClip(f))
        value.update(masterOffset=master, lane='lead')
        save(out / f'{key}.acoustic.json', value)
        np.savez_compressed(out / f'{key}.evidence.npz', **features)
        inference[key] = time.perf_counter()-tick
        print(key, len(value['candidates']), 'independently generated candidates', flush=True)
    save(out / 'acoustic-cost.json', dict(trainSeconds=train_seconds, songSeconds=inference,
         peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
