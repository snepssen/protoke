"""Reproduce the published paths and evaluate ownership, preservation and identity."""
from collections import Counter, defaultdict
from pathlib import Path
import sys
import numpy as np
from attributes import centre, choose, describe
from benchmark import boundaries, stats
from sound_inputs import W, read, save
from sound_learn import anchor
from sound_score import assign
from states import load_rows
from experiment import E16

TOLERANCES = (10, 20, 30, 50, 100)


def main(out):
    rows = load_rows()
    frozen = read(E16 / 'paths.json')
    ranks = read(E16 / 'rank.json')
    frozen_methods = ('E13', 'E14', 'E15strict', 'E15add', 'state', 'stateAdd')
    paths = {m: frozen[m] for m in frozen_methods}
    paths.update({m: ranks[m]['paths'] for m in ('intact323', 'intact349')})
    paths.update(read(out / 'paths.json'))
    controls = read(E16 / 'controls.json')
    pred = read(E16 / 'predictions.json')
    edits = read(out / 'edits.json')
    hierarchy = read(out / 'candidates.json')['clips']
    old = read(W / 'acoustic.json')
    for k, row in rows.items():
        row['novelty'] = old[k]['edges']['spectral'][0]
    matches = {}
    streams = {k: {} for k in rows}
    availability = {}
    open_summary = Counter()
    relationships = {}
    for k, r in rows.items():
        merged = paths['allHypotheses'][k]
        state = pred[k]['state']
        e16_pool = sorted({tuple(p) for seq in [state['pairs'], *state['budgets'].values()] for p in seq})
        availability[k] = {}
        for tag, pool in [('E16', e16_pool), ('E17', merged)]:
            hit = len(assign(pool, r['reference'], .03 * r['sr']))
            availability[k][tag] = dict(unrestricted=hit, quota323=min(hit, len(frozen['E13'][k])),
                                        quota349=min(hit, len(frozen['E15add'][k])))
        compatible = []
        refs = r['reference']
        proposals = np.array(merged).reshape(-1, 2)
        for span in refs:
            compatible.append(proposals[np.max(abs(proposals - span), axis=1) <= .03 * r['sr']])
        for i, first in enumerate(refs):
            for j in range(i + 1, len(refs)):
                second = refs[j]
                if max(first[0], second[0]) >= min(first[1], second[1]):
                    continue
                choices = [(a.tolist(), b.tolist()) for a in compatible[i] for b in compatible[j]
                           if not np.array_equal(a, b) and max(a[0], b[0]) < min(a[1], b[1])]
                relationships.setdefault(k, []).append(dict(
                    referenceIds=[r['eligible'][i]['id'], r['eligible'][j]['id']],
                    compatibleOverlapCount=len(choices), example=choices[0] if choices else None))
        open_summary.update('startUnknown' if u['start'] is None else 'endUnknown'
                            for u in hierarchy[k]['unresolved'] if any(v is not None
                            for v in (u['start'], u['end'])))
        open_summary['bothUnknown'] += sum(u['start'] is None and u['end'] is None
                                           for u in hierarchy[k]['unresolved'])
    summary = {}
    for method, clips in paths.items():
        full, matches[method] = stats(rows, clips)
        summary[method] = full
        for k, row in rows.items():
            spans = paths[method][k]
            streams[k][method] = dict(edges=[[a for a, _ in spans], [b for _, b in spans]])
            if method == 'state':
                streams[k]['stateEffective'] = dict(edges=pred[k]['state']['edges'])
        full['edgesFromCompleteSpans'] = boundaries(rows, streams, method)
        full['hitsByTolerance'] = {ms: sum(len(assign(spans, rows[k]['reference'],
                   ms * rows[k]['sr'] / 1000)) for k, spans in clips.items()) for ms in TOLERANCES}
        matched_short = total_short = 0
        for k, row in rows.items():
            for e in row['eligible']:
                if e['end'] - e['start'] <= .080 * row['sr']:
                    total_short += 1
                    matched_short += e['id'] in matches[method][k]
        full['short'] = dict(hits=matched_short, reference=total_short)
    for m, n, h in [('E13', 323, 149), ('E15strict', 323, 153), ('E15add', 349, 161),
                    ('intact323', 323, 164), ('intact349', 349, 171), ('state', 497, 219),
                    ('stateAdd', 638, 248)]:
        assert (summary[m]['n'], summary[m]['hits'], summary[m]['ref']) == (n, h, 459)
    for k in rows:
        assert set(matches['E15add'][k]) <= set(matches['stateAdd'][k])
    assert sum(v['E16']['quota323'] for v in availability.values()) == 227

    # Compare interval identity independently of how Hungarian ties allocate proposals.
    losses = {}
    cases = {}
    identity = defaultdict(list)
    for method, clips in paths.items():
        comparison = {}
        for baseline in ('E13', 'E15strict', 'E15add', 'intact323', 'intact349'):
            total = Counter()
            by_song = defaultdict(Counter)
            clips_delta = {}
            for k, row in rows.items():
                previous, current = matches[baseline][k], matches[method][k]
                lost = sorted(previous.keys() - current.keys())
                gained = sorted(current.keys() - previous.keys())
                base = list(map(tuple, paths[baseline][k]))
                picked = set(map(tuple, clips[k]))
                removed = set(base) - picked
                # Neighbour of a removed span in the ordered baseline.
                order = sorted(base)
                neighbours = {q for i, p in enumerate(order) if p in removed
                              for q in order[max(0, i - 1):i + 2] if q not in removed}
                affected = [j for j in lost if base[previous[j]] in neighbours]
                c = dict(lost=len(lost), gained=len(gained), preserved=len(previous) - len(lost),
                         removedSpans=len(removed), lostAdjacent=len(affected))
                by_song[row['song']].update(c)
                total.update(c)
                if lost or gained:
                    clips_delta[k] = dict(lost=lost, gained=gained, lostAdjacent=affected)
            comparison[baseline] = dict(total=total, byRecording=by_song, clips=clips_delta)
        losses[method] = comparison
        for k in ('T01', 'T02', 'T43'):
            row = rows[k]
            case = cases.setdefault(k, dict(rate=row['sr'], reference=row['events'], branches={}))
            case['branches'][method] = dict(proposals=clips[k], hits=len(matches[method][k]),
                       matched=matches[method][k], edits=edits[k].get(method, []))
        for k, row in rows.items():
            with np.load(E16 / 'attributes' / f'{k}.npz') as data:
                p = data['scores']
            for e in row['eligible']:
                family = anchor(e['label'])
                if family == 'open':
                    continue
                i = matches[method][k].get(e['id'])
                if i is None:
                    forced = selective = 'missing'
                else:
                    a, b = clips[k][i]
                    v = p[centre(row, a, b)].mean(0)
                    forced, selective = choose(v, 0), choose(v)
                identity[method, 'forced'].append((family, forced))
                identity[method, 'selective'].append((family, selective))
    frozen_recognition = read(E16 / 'recognition.json')
    save(out / 'benchmark.json', dict(methods=summary,
        ceiling={tag: {mode: sum(v[tag][mode] for v in availability.values()) for mode in
                  ('unrestricted', 'quota323', 'quota349')} for tag in ('E16', 'E17')},
        ceilingByClip=availability, unresolved=open_summary,
        E16OpenEdgeMetrics=read(E16 / 'benchmark.json')['state']['boundary'],
        E16Controls={k: controls[k] for k in ('digital', 'sustain', 'crossed')},
        conditionalFamily=frozen_recognition['conditional']['continuous'],
        jointFamily={method: {name: describe(identity[method, name]) for name in
                              ('forced', 'selective')} for method in paths}))
    save(out / 'retention.json', losses)
    save(out / 'matches.json', matches)
    save(out / 'regressions.json', cases)
    save(out / 'overlaps.json', relationships)
    print('Reproduced seven frozen path results and reference-assisted E16 ceiling')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
