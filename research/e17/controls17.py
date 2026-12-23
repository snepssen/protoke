"""Use the E16 controls and excerpts with the frozen adaptive restart rule."""
from collections import Counter, defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from controls import apply, crossed, measured, TAGS
from continuity import C
from ownership import Evidence
from samples import fixtures
from sound_inputs import R, W, read, save
from sound_score import assign
from states import fit, load_rows, make_row

E16 = R / 'runs/e16'


def adaptive(row, co, scores, on, learned, sustained_guard=False):
    regions = list(zip(on, on[1:]))
    e = Evidence(row, dict(coherence=co, state=scores['state']), learned, [], regions, ([], []))
    if sustained_guard:
        # Keep the scored cut only if a coherent region has a substantial physical interruption.
        e.restart[(co[:, 3] >= .80) & (e.features[:, 9] < 16)] = 0
    _, extra = e.seeds(True)
    return extra


def main(out):
    rows = list(load_rows().values())
    models = [fit(rows, pitched) for pitched in (False, True)]
    calibration = read(E16 / 'folds.json')
    settings = {tag: np.median([v['settings'][tag] for v in calibration.values()], axis=0)
                for tag in TAGS}
    prior = read(E16 / 'controls.json')
    old = {r['name']: r for r in read(W / 'controls.json')}
    digital, details, sustain = defaultdict(Counter), {}, {}
    start = time.perf_counter()
    for f in fixtures('test'):
        row = measured(f.x, f.sr)
        attacks, co, scores = apply(row, models, settings)
        legacy = old[f.name]
        e13 = (legacy['attacks'], legacy['releases'])
        extra = adaptive(row, co, scores, attacks['state'], e13)
        choice = sorted(set(attacks['state']) | set(extra))
        guarded = sorted(set(attacks['state']) | set(adaptive(row, co, scores, attacks['state'], e13, True)))
        details[f.name] = dict(extra=extra, adaptive=choice, strongerInterruptions=guarded, rate=f.sr)
        if f.group == 'sustain':
            assert attacks['state'] == prior['sustain'][f.name]['state']
            sustain[f.name] = dict(E13=e13[0], state=attacks['state'], adaptive=choice, strongerInterruptions=guarded)
            continue
        for tag, spans in [('state', attacks['state']), ('adaptive', choice), ('strongerInterruptions', guarded), ('E13', e13[0])]:
            linked = assign(spans, [a for a, _, _ in f.events], .030 * f.sr)
            digital[tag].update(n=len(spans), matched=len(linked),
                repeat=sum(i in linked and e[2] == 'repeat' for i, e in enumerate(f.events)))
    assert digital['state'] == prior['digital']['state']
    trials = []
    for row, case in crossed():
        attacks, co, scores = apply(row, models, settings)
        extra = adaptive(row, co, scores, attacks['state'], ([], []))
        def centre(samples):
            return any(abs(p - .5 * row['sr']) <= .030 * row['sr'] for p in samples)
        trials.append(dict(**case, adaptive=centre(extra + attacks['state']), state=centre(attacks['state']),
                           added=centre(extra)))
    passages = {}
    definitions = dict(C['cases'], eeps=['poor', 40, 49], objections=['poor', 196, 205])
    for key, (_, start_at, end_at) in definitions.items():
        with np.load(R / f'runs/e10/{key}.npz') as raw:
            y = raw['y']
            row = make_row(dict(t=raw['t'], x=raw['x'], p=raw['p'], sr=48000, frames=len(y)))
        with np.load(E16 / 'passages' / f'{key}.npz') as data:
            co, scores = data['coherence'], {'state': data['state']}
        on = prior['passages'][key]['attacks']['state']
        t = time.perf_counter()
        extra = adaptive(row, co, scores, on, ([], []))
        composition = time.perf_counter() - t
        guarded = adaptive(row, co, scores, on, ([], []), True)
        passages[key] = dict(start=start_at, end=end_at, state=on, adaptive=sorted(set(on + extra)),
                             new=extra, strongerInterruptions=guarded, pitch=prior['passages'][key]['pitchSamples'])
        if key == 'chant':
            # Exercise the unchanged native-rate feature kernels on an uninterrupted 23 s excerpt.
            t = time.perf_counter()
            waveform_row = measured(y, 48000)
            elapsed_measure = time.perf_counter() - t
            t = time.perf_counter()
            attack, actual_co, actual_scores = apply(waveform_row, models, settings)
            adaptive(waveform_row, actual_co, actual_scores, attack['state'], ([], []))
            elapsed_compose = time.perf_counter() - t
            longer = dict(audioSeconds=len(y) / 48000, cacheCompositionSeconds=composition,
                waveformMeasurementSeconds=elapsed_measure, waveformStateAndComposeSeconds=elapsed_compose)
    save(out / 'controls.json', dict(digital=digital, fixtures=details, sustain=sustain,
        crossed=trials, passages=passages))
    save(out / 'control-cost.json', dict(seconds=time.perf_counter() - start,
        peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, longer=longer))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
