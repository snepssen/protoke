"""Verify original clocks, the silence/omission path, and replay determinism."""
from pathlib import Path
import math
import sys
import numpy as np
from align18 import decode
from lattice18 import group_alignment, routes
from sound_inputs import R, read, save, digest
from acoustics18 import TRACKS
from align18 import NATIVE


def freeze(out):
    frozen = read(Path('../e13/frozen.json'))['manifest']['inputs']
    paths = [p for p in frozen if 'annotation-e3' in p or
             p.startswith('runs/e12/') or p.endswith('native_word_timeline.json')]
    for rel in paths:
        assert digest(R/rel)==frozen[rel], rel
    other = [R/f'runs/e13/{key}-selected.json' for key in ('dev','evaluation')]
    other.extend([NATIVE/f'{k}-lyrics.txt' for k in TRACKS])
    other.extend(R/f'runs/{v}/results.sha256' for v in ('e16','e17'))
    save(out/'inputs.json',dict(legacy={rel:frozen[rel] for rel in paths},
                               ancillary={str(p.relative_to(R)):digest(p) for p in other}))


def verify(out):
    karaoke = read(out/'karaoke.json')['clips']
    for k in TRACKS:
        clip = read(out/f'{k}.acoustic.json')
        words = read(out/f'{k}.alignment.json')
        item = karaoke[k]
        rate, origin = clip['rate'], clip['masterOffset']
        assert rate == item['rate'] == words['rate']
        assert origin == item['masterOffset'] == words['masterOffset']
        assert len(item['words']) == len(words['rawNative'])
        source = {u['id']:(u['start'],u['end']) for u in clip['candidates']}
        assert all(0<=a<b<=clip['frames'] for a,b in source.values())
        linked = set()
        for w in item['words']:
            for g in w['groups']:
                if g['occurrenceId'] is None:
                    assert g['start'] is None and g['end'] is None
                else:
                    linked.add(g['occurrenceId'])
                    assert source[g['occurrenceId']] == (g['start'],g['end'])
        assert set(item['unassignedOccurrenceIds']) == source.keys()-linked
        with np.load(out/f'{k}.evidence.npz') as data,np.load(R/f'runs/e12/{k}.npz') as raw:
            np.testing.assert_array_equal(data['samples']+origin,raw['t'])
    t02 = read(out/'local-lattice.json')['T02']
    assert any(q['raw']=='sentenceas' and q['alternative']==['sentence','has'] and
               any(p['acousticCandidates'] for p in q['acoustic']) for q in t02['alternatives'])
    hypotheses = routes('has')
    assert {'recognised','stutter','repeat','omission'} <= {p['kind'] for p in hypotheses}
    _, links = group_alignment(hypotheses[0]['groups'], [], 0,4800,48000)
    assert links and all(p['start'] is None and p['occurrenceId'] is None for p in links)
    row = dict(raw='has', options=[dict(start=0,end=4800,acoustic=0.,pronunciation=0.,prior=True)],
               omission=dict(preferred=True))
    assert decode([row],'pronunciation',48000,allow_omissions=True)[0]['omitted']
    b = read(out/'benchmark.json')['splits']
    for name,total in [('development',382),('evaluation',240)]:
        assert b[name]['native']['timing']['100']['work']==total
    print('Verified eight source clocks, independent occurrence retention, optional silence and T02')


def compare(a,b):
    for p in sorted(a.glob('*.json')):
        if p.name.endswith('-cost.json') or p.name=='results.sha256':
            continue
        if p.name in ('REPORT.json',):
            continue
        q = b/p.name
        assert read(p)==read(q),p.name
    for p in sorted(a.glob('*.evidence.npz')):
        with np.load(p) as x,np.load(b/p.name) as y:
            for field in x.files:
                np.testing.assert_array_equal(x[field],y[field])
    print('Reproduced karaoke proposals, pronunciations, evidence arrays and workload results')


if __name__ == '__main__':
    args = sys.argv[1:]
    if args[0]=='freeze':
        freeze(Path(args[1]))
    else:
        verify(Path(args[0]))
        if len(args)>1:
            verify(Path(args[1]))
            compare(*map(Path,args))
