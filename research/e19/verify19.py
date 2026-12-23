"""Verify frozen inputs, manual protection and deterministic E19 outputs."""
from pathlib import Path
import sys
import numpy as np
from groups19 import null_link
from junction19 import apply_pairs, choose_pair, relation
from sound_inputs import R, read, save, digest, W

E18 = R/'runs/e18'
E17 = R/'runs/e17'
E16 = R/'runs/e16'


def freeze(out):
    source = [E18/'results.sha256',E17/'results.sha256',E16/'results.sha256',
              R/'runs/e12/replay/links.json',R/'runs/e13/controls.json',R/'runs/e10/chant.json',
              W/'primary.sha256',R/'runs/e10/continuity.pt']
    keys = ('eeps','yodel','slow','firework','chant','repeats','objections')
    source += [R/f'runs/e10/{k}.npz' for k in keys]
    source += [R/f'runs/e12/{k:02}.npz' for k in range(1,9)]
    source += sorted((R/'corpora/annotation-e3').glob('*/*annotations.json'))
    source += sorted((R/'runs/e10/input').glob('*/sing/*.*'))
    for tag in ('overlap','chops'):
        source += sorted((R/'runs/e11').glob(f'{tag}.clip.json'))
        source += sorted((R/'runs/e11').glob(f'{tag}.lead.wav'))
        source += sorted((R/'runs/e11').glob(f'{tag}.backing.wav'))
    source += sorted(W.glob('T*.npz'))
    frozen = read(E18/'inputs.json')['legacy']
    for path in source:
        rel = str(path.relative_to(R))
        if rel in frozen:
            assert digest(path)==frozen[rel], rel
    save(out/'inputs.json', {str(path.relative_to(R)):digest(path) for path in source})


def locks():
    class Fake:
        rate = 10000
        frames = 10000
        @property
        def evidence(self):
            return self
        def snapshot(self,sample,rate):
            return dict(voicing=1.,frication=.5,coherence15=.7)
        def edge(self,sample,kind,axis):
            return 1. if sample in (2900,3000) else .6
        def local(self,a,b):
            return []
    f = Fake()
    # Existing shared events can overlap. Locked endpoints have no alternate coordinates.
    assert relation(3000,2900,f.rate)=='contact'
    p = choose_pair(f,(2000,3000),(2800,4200),'vowel','noise',[2500,3000],[2800,3100],True,True)
    assert p['prior']['relation']=='overlap'
    assert len(p['alternatives'])==1 and p['proposal']['attack']==2800 and p['proposal']['release']==3000
    original = np.array([[2000,3000],[2800,4200]])
    np.testing.assert_array_equal(original,apply_pairs(original,[p],f.rate,0))
    unknown = null_link(('unknown',()),[7,9])
    assert unknown['start'] is None and unknown['end'] is None and unknown['unresolvedEvidence']==[7,9]


def verify(out):
    locks()
    layer = read(out/'hierarchy.json')
    assert layer['clock']=='integer master samples'
    candidate = read(out/'word-proposals.json')
    b = read(out/'word-benchmark.json')
    assert b['coverage']['total']['wordCount']==1616
    for k,row in layer['clips'].items():
        prior = read(E18/f'{k}.acoustic.json')
        source = read(E18/f'{k}.alignment.json')['rawNative']
        offset, rate = row['excerptOriginSample'], row['masterRate']
        assert len(row['events'])==len(prior['candidates'])
        events = {q['id']:q for q in row['events']}
        assert set(events)=={u['id'] for u in prior['candidates']}
        assert set(row['unassignedEventIds'])=={q['id'] for q in row['events'] if not q['associationWordIds']}
        for u in prior['candidates']:
            assert (events[u['id']]['startSample'],events[u['id']]['endSample'])==(
                      u['start']+offset,u['end']+offset)
        for word,w in zip(row['words'],source):
            assert [word['startSample'],word['endSample']]==[round(w['start']*rate),round(w['end']*rate)]
            assert set(q for g in word['soundGroups'] for q in g['occurrenceIds']) <= events.keys()
            if word['manualLock'] or b['selectedMargin'] is None:
                assert candidate[k]['accepted'][word['id']]==[word['startSample'],word['endSample']]
            if word['resolution']=='sound-group':
                assert all(word['startSample']<=s['startSample']<s['endSample']<=word['endSample']
                           for s in word['soundGroups'])
    assert len(read(out/'figures.json'))>=9
    print('Verified sound and word clocks, unchanged protected timing, independent IDs and manual locks')


def compare(a,b):
    for p in a.glob('*.json'):
        if p.name.endswith('-cost.json'):
            continue
        assert digest(p)==digest(b/p.name),p.name
    for p in (a/'figures').glob('*.png'):
        assert digest(p)==digest(b/'figures'/p.name),p.name
    for folder in ('natural','nus'):
        for p in (a/folder).glob('*.npz'):
            with np.load(p) as x,np.load(b/folder/p.name) as y:
                for key in x.files:
                    np.testing.assert_array_equal(x[key],y[key])
    print('Reproduced benchmarks, hierarchy, ownership candidates, acoustic controls and figures')


if __name__ == '__main__':
    args = sys.argv[1:]
    if args[0]=='freeze':
        freeze(Path(args[1]))
    else:
        verify(Path(args[0]))
        if len(args)>1:
            verify(Path(args[1]))
            compare(*map(Path,args))
