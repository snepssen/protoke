"""Reproduce the E18 word findings and classify its original regressions."""
from collections import Counter
from pathlib import Path
import sys
import numpy as np
from evaluate18 import inputs, measure, summary, SPLITS
from sound_inputs import R, read, save

E18 = R / 'runs/e18'


def main(out):
    rows = inputs(E18)
    b = read(E18 / 'benchmark.json')
    internal = read(E18 / 'internal.json')['byCondition']['oracle']
    nonlexical = read(E18 / 'nonlexical.json')['totals']
    variants = {'native':240, 'E13':201, 'acoustic':289, 'pronunciation':280}
    results = {}
    for mode, expected in variants.items():
        stats = summary([measure(rows[k], rows[k]['final'][mode]) for k in SPLITS['evaluation']])
        assert stats['timing'][100]['work'] == b['splits']['evaluation'][mode]['timing']['100']['work'] == expected
        results[mode] = stats
    pron = results['pronunciation']
    assert np.allclose([pron['startErrorMs'][0], pron['endErrorMs'][0], pron['startErrorMs'][2]],
                       [21.55,40.15,160.985], atol=.002)
    assert (pron['timing'][100]['wordLost'], pron['timing'][100]['wordGained']) == (102,62)
    assert [internal['lattice'][k] for k in ['reference','predicted','hit30']] == [48,31,26]
    assert internal['uniform']['hit30'] == 12
    assert [nonlexical[k]['intervals'] for k in ('independentProtected','independentPool','pronunciationLinks')] == [17,23,2]
    assert nonlexical['independentPool']['reference'] == 46

    cases = {}
    counts = Counter()
    for k in SPLITS['evaluation']:
        row = rows[k]
        ref, path, prior = row['official'], row['final']['pronunciation'], row['before']
        shifts = row['pipeline']['modes']['pronunciation']
        records = []
        for i,j in row['links']:
            wanted = np.array([ref[j]['start'],ref[j]['end']])
            old = (prior[i]-wanted)*1000
            new = (path[i]-wanted)*1000
            if max(abs(old)) > 100 or max(abs(new)) <= 100:
                continue
            errors = []
            for axis,key in enumerate(('onset','release')):
                if abs(new[axis]) <= 100:
                    continue
                q = path[i,axis]
                neighbours = ref[max(0,j-2):j]+ref[j+1:j+3]
                if any(abs(q-r[e]) <= .030 for r in neighbours for e in ('start','end')):
                    category = 'near-neighbour-edge'
                elif wanted[0]+.030 < q < wanted[1]-.030:
                    category = 'inside-own-word'
                elif any(r['start']+.025 < q < r['end']-.025 for r in neighbours):
                    category = 'inside-neighbour-word'
                else:
                    category = 'outside-nearby-word-interiors'
                errors.append(dict(side=key,direction='late' if new[axis]>0 else 'early',
                                   category=category,priorMs=old[axis],proposalMs=new[axis]))
                counts.update([f'{key}:{category}',f'{key}:total',f'{key}:{"late" if new[axis]>0 else "early"}'])
            records.append(dict(index=i,referenceIndex=j,word=ref[j]['text'],reference=wanted,
                                prior=prior[i],proposal=path[i],errors=errors,
                                route=shifts[i]['route'],groups=shifts[i]['groups']))
        cases[k] = dict(name=row['ann']['name'],lost=records,
              counts=Counter(f'{b["side"]}:{b["category"]}' for r in records for b in r['errors']),
              lostWords=len(records),netWork=measure(row,path)[0]['timing'][100]['work']-
                      measure(row,prior)[0]['timing'][100]['work'])
    assert sum(v['lostWords'] for v in cases.values())==102
    save(out/'baseline.json',dict(word=results,internal=internal,nonlexical=nonlexical))
    save(out/'failures.json',dict(categories=counts,clips=cases,
        qualification='Timing geometry categories. They do not prove which vocal or instrumental source generated an edge.'))
    print(dict(counts),flush=True)
    for k,c in cases.items():
        print(k,c['lostWords'],c['netWork'],dict(c['counts']),flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
