"""Outer-held-out ownership and temporal composition from precomputed observations."""
from collections import defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from attributes import FAMILIES, centre, choose
from states import load_rows
from sound_inputs import ORIGINAL, R, W, read, save, digest
from ownership import (Evidence, candidates, conflicts, edge_curves, fit_score,
                       interval_features, train_ends, selector, ADDITION_THRESHOLDS)

E16 = R / 'runs/e16'


def evidence(key, row, folder, meta, old):
    with np.load(folder / f'{key}.npz') as data:
        trace = {field: data[field] for field in ('state', 'coherence')}
    return Evidence(row, trace, meta['learned'], meta['base'], meta['region'], old['edges']['spectral'])


def interval_training(training, end_models):
    all_x, all_y = [], []
    for e, row in training:
        curves = edge_curves(e, end_models)
        pool, _, _ = candidates(e, curves)
        reference = np.array(row['reference']).reshape(-1, 2)
        for span, sources in pool.items():
            a, b = span
            middle = row['mask'][e.frame(a):max(e.frame(a) + 1, e.frame(b))]
            matched = bool(len(reference) and np.min(np.max(abs(reference - span), axis=1))
                           <= .03 * e.rate)
            if not matched and not middle.mean() >= .65:
                continue
            all_x.append(interval_features(e, span, sources, curves))
            all_y.append(matched)
    return fit_score(all_x, all_y), [int(sum(all_y)), len(all_y)]


def score_candidates(e, curves, pool, estimator):
    vectors = [interval_features(e, span, source, curves) for span, source in pool.items()]
    if not vectors:
        return {}
    order = sorted(zip(pool, estimator.predict_proba(vectors)[:, 1]),
                   key=lambda item: (-item[1], item[0]))
    return dict(order)


def layers(key, row, e, pool, ranked, selections, restarts, learned, pred, legacy):
    ids = {span: i + 1 for i, span in enumerate(sorted(pool))}
    regions = [dict(id=i, start=a, end=b) for i, (a, b) in enumerate(e.regions, 1)]
    with np.load(E16 / 'attributes' / f'{key}.npz') as attrs:
        probability = attrs['scores']
        pitch = attrs['hz'].copy()
        motion = attrs['semitones']
    old_sounds = {(u['start'], u['end']): u['sound'] for u in legacy['units']
                  if u['end'] is not None}
    overlaps_protected = {p: [ids[q] for q in e.base if p != q and conflicts(p, q, e.rate)]
                          for p in pool}
    selected = set(selections['protected50'])
    units = []
    for span, i in ids.items():
        a, b = span
        probs = probability[centre(row, a, b)].mean(0)
        sound = dict(coarse=choose(probs), probability=dict(zip(FAMILIES, probs)),
                     literal='', strength=0)
        protected = span in e.base
        if span in selected:
            status = 'selected'
        elif ranked[span] >= .50 or protected:
            status = 'supported-alternative'
        else:
            status = 'weak-candidate'
        units.append(dict(id=i, start=a, end=b, status=status, protected=protected,
                          sources=sorted(pool[span]), score=ranked[span],
                          regionIds=[r['id'] for r in regions if a < r['end'] and r['start'] < b],
                          conflictsProtected=overlaps_protected[span], sound=sound,
                          legacySound=old_sounds.get(span)))
    on, off = learned
    open_edges = {(p, None) for p in on if not any(a == p for a, _ in e.base)}
    open_edges |= {(None, p) for p in off if not any(b == p for _, b in e.base)}
    starts, ends = pred['state']['edges']
    if starts:
        open_edges.update([(None, ends[0]), (starts[-1], None)])
    else:
        open_edges.add((None, None))
    unresolved = [dict(start=a, end=b, status='unresolved') for a, b in
                  sorted(open_edges, key=lambda span: tuple(-1 if p is None else p for p in span))]
    # A pitch movement is an observation over a ~60 ms support window.
    magnitude = np.where(np.isfinite(motion), abs(motion), 0.)
    from scipy.signal import find_peaks
    from scipy.ndimage import uniform_filter1d
    pitch_idx = find_peaks(magnitude, height=1.0, distance=32)[0]
    modulations = [dict(kind='pitch-movement', sample=int(row['t'][i]), semitones=float(motion[i]),
                        hz=float(pitch[i]) if pitch[i] > 0 else None) for i in pitch_idx]
    level = e.x[:, 30]
    accent = uniform_filter1d(level, 9) - uniform_filter1d(level, 65)
    energy_idx = find_peaks(accent, height=8, distance=24)[0]
    modulations.extend(dict(kind='energy-accent', sample=int(row['t'][i]),
                            relativeDb=float(accent[i])) for i in energy_idx)
    modulations.sort(key=lambda item: (item['sample'], item['kind']))
    ordered = sorted(selected)
    relationships = []
    for left, right in zip(ordered, ordered[1:]):
        gap = right[0] - left[1]
        relation = 'contact' if abs(gap) <= .003 * e.rate else ('overlap' if gap < 0 else 'gap')
        relationships.append(dict(left=ids[left], right=ids[right], signedGapSamples=gap, relation=relation))
    return dict(recording=row['song'], rate=e.rate, frames=e.frames, masterOffset=row['offset'],
        lane=row['lane'], regions=regions, modulations=modulations, restartSamples=restarts,
        evidence=dict(coherence=f'{key}.npz', attributes=f'attributes/{key}.npz',
                      priorRun='e16', ownership=f'ownership/{key}.npz'),
        candidates=units, unresolved=unresolved, relationships=relationships,
        paths={tag: [ids[p] for p in spans] for tag, spans in selections.items()
               if tag != 'independent' or all(p in ids for p in spans)})


def main(out):
    start_time = time.perf_counter()
    for file in ('reviewed.json', 'master.json'):
        assert digest(ORIGINAL / file) == read(W / 'lock.json')[str(ORIGINAL / file)]
    rows = load_rows()
    songs = sorted({r['song'] for r in rows.values()})
    old = read(W / 'acoustic.json')
    paths = read(E16 / 'paths.json')
    pred = read(E16 / 'predictions.json')
    selections = defaultdict(dict)
    outputs, edits, models = {}, {}, {}
    cost = {}
    (out / 'ownership').mkdir()
    for i, held in enumerate(songs):
        training = []
        for j, song in enumerate(songs):
            if j == i:
                continue
            folder = out / 'nested' / '-'.join(map(str, sorted((i, j))))
            manifest = read(folder / 'manifest.json')
            assert held not in manifest['modelTrain'] and song not in manifest['modelTrain']
            for k, row in rows.items():
                if row['song'] == song:
                    training.append((evidence(k, row, folder, manifest['observations'][k], old[k]), row))
        t = time.perf_counter()
        ends = train_ends(training)
        interval, supervision = interval_training(training, ends)
        model_list = ends + [interval]
        models[held] = dict(supervision=supervision, fitSongs=[s for s in songs if s != held],
            models=[dict(mean=m[0].mean_, scale=m[0].scale_, weights=m[1].coef_[0],
                         intercept=m[1].intercept_[0]) for m in model_list])
        train_cost = time.perf_counter() - t
        t = time.perf_counter()
        for k, row in rows.items():
            if row['song'] != held:
                continue
            base = paths['E15add'][k]
            meta = dict(learned=old[k]['edges']['learned'], base=base, region=paths['state'][k])
            e = evidence(k, row, E16, meta, old[k])
            curves = edge_curves(e, ends)
            pool, owned, restarts = candidates(e, curves)
            selected = dict(independent=owned,
                ownershipHypotheses=[p for p, source in pool.items() if source &
                                     {'protected', 'state', 'owned-state'}],
                allHypotheses=list(pool))
            ranked = score_candidates(e, curves, pool, interval)
            for threshold in ADDITION_THRESHOLDS:
                name = f'protected{round(threshold * 100)}'
                selected[name], _ = selector(e, ranked, list(e.base), 0, threshold, treatment='add')
            edits[k] = {}
            for quota, tag in [(323, 'E15strict'), (349, 'E15add')]:
                baseline = list(map(tuple, paths[tag][k]))
                assert set(baseline) <= set(e.base)
                for margin in (.04, .12, .20):
                    name = f'refine{quota}m{round(margin * 100)}'
                    selected[name], edits[k][name] = selector(e, ranked, baseline, margin, .50,
                                                              treatment='refine')
            for name, spans in selected.items():
                selections[name][k] = spans
            outputs[k] = layers(k, row, e, pool, ranked, selected, restarts, meta['learned'],
                                pred[k], old[k])
            np.savez_compressed(out / 'ownership' / f'{k}.npz', samples=e.t, onset=curves[:, 0],
                                release=curves[:, 1], restart=e.restart)
        cost[held] = dict(fitSeconds=train_cost, heldInferenceSeconds=time.perf_counter() - t)
        print('Held out', held, flush=True)
    save(out / 'models.json', models)
    save(out / 'paths.json', selections)
    save(out / 'edits.json', edits)
    selected_path = 'protected50'
    save(out / 'candidates.json', dict(schema='protoke.research.hierarchical/1',
                                      officialPath=selected_path, clips=outputs))
    save(out / 'selected.json', dict(schema='protoke.research.articulations/1', path=selected_path,
        clips={k: dict(rate=v['rate'], frames=v['frames'], masterOffset=v['masterOffset'],
                       lane=v['lane'], regions=v['regions'], modulations=v['modulations'],
                       unresolved=v['unresolved'], relationships=v['relationships'],
                       occurrences=[u for u in v['candidates'] if u['status'] == 'selected'])
               for k, v in outputs.items()}))
    save(out / 'cost.json', dict(folds=cost, seconds=time.perf_counter() - start_time,
        peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
        modelParameters=sum(len(m['weights']) + 1 for m in next(iter(models.values()))['models'])))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
