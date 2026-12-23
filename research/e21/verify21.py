"""Freeze concrete inputs and check sample, control and replay invariants."""
from pathlib import Path
import sys
import numpy as np
from features import CFG
from sound_inputs import ORIGINAL, R, W, digest, read, save

E20=R/'runs/e20'


def freeze(out):
    used=[ORIGINAL/'master.json',W/'acoustic.json',W/'primary.sha256']
    used+=list(W.glob('T*.npz'))
    used+=sorted((R/'corpora/annotation-e3').glob('*/*annotations.json'))
    for stage,globs in {
        'e10':('continuity.pt','*.npz','input/*/sing/*.txt','input/*/sing/*.wav'),
        'e12':('0[1-8].npz',),
        'e16':('results.sha256','cues.json','folds.json','T*.npz','passages/*.npz'),
        'e17':('results.sha256','candidates.json','models.json','controls.json','ownership/T*.npz'),
        'e18':('results.sha256','*.acoustic.json','*.alignment.json','*.evidence.npz'),
        'e19':('results.sha256','hierarchy.json','failures.json','benchmark.json'),
        'e20':('results.sha256','adaptive.json','families.json','controls.json','inputs.json',
               'internal.json','ownership.json','benchmark.json'),
    }.items():
        for pattern in globs:
            used+=(R/'runs'/stage).glob(pattern)
    for name in CFG['fixtureTest']:
        paths=[R/'runs/e9/takes'/f'{name}.wav',R/'derived/e6-fixtures/takes'/f'{name}.wav']
        used.append(next(p for p in paths if p.is_file()))
    prior=read(E20/'inputs.json')
    used += [R/p for p in prior]
    checks={str(p.relative_to(R)):digest(p) for p in sorted(set(used))}
    assert all(checks[p]==value for p,value in prior.items())
    save(out/'inputs.json',checks)


def verify(out):
    assert digest(out/'baseline-e20/families.json')==digest(E20/'families.json')
    original=read(E20/'adaptive.json')
    songs=read(out/'decoder-songs.json')
    by=songs['frozen']
    assert (by['words'],by['wordsWithLandmarks'],by['distinctPresentationCuts'])==(1616,799,1152)
    assert sum(map(len,(v['events'] for v in read(R/'runs/e19/hierarchy.json')['clips'].values())))==11420
    lock=sum(w['publishedWord']['manualLock'] for v in original['clips'].values() for w in v['words'])
    trial=read(out/'internal.json')
    assert len(trial['rows'])==380
    expected=list(zip(trial['rows'],read(E20/'internal.json')['rows']))
    assert all(a['E20Broad']==b['Bjoint'] and a['E20Protected']==b['partial'] and
               a['outer']==b['outer'] and a['reference']==b['reference'] for a,b in expected)
    for row in trial['rows']:
        assert row['E20Protected']==row['performerProtected']
    example=songs['denseExample']['combined']
    assert example['E20']['publishedWord']==example['E21']['publishedWord']
    assert len(list((out/'figures').glob('*.png')))==7
    trace=read(out/'continuity.json')
    for key in trace['passages']:
        with np.load(out/'traces'/f'{key}.npz') as raw,np.load(R/f'runs/e10/{key}.npz') as old:
            np.testing.assert_array_equal(raw['samples'],old['t'])
    assert any(q['distance'][1]>0 for q in trace['similarity']['naturalNo']['choices'])
    print(f'E21 verified. 1,616 fixed words ({lock} manual locks in this benchmark), '
          '11,420 independent candidates and all 380 frozen timing comparisons.')


def compare(a,b):
    for x in sorted(a.rglob('*')):
        if not x.is_file() or x.name.endswith('-cost.json') or x.name=='results.sha256':
            continue
        counterpart=b/x.relative_to(a)
        if x.suffix=='.npz':
            with np.load(x) as left,np.load(counterpart) as right:
                assert left.files==right.files
                for field in left.files:
                    np.testing.assert_array_equal(left[field],right[field])
        else:
            assert digest(x)==digest(counterpart),x
    print('Independent replay matched evidence, figures, benchmark and input hashes.')


if __name__=='__main__':
    args=sys.argv[1:]
    if args[0]=='freeze':
        freeze(Path(args[1]))
    else:
        verify(Path(args[0]))
        if len(args)>1:
            verify(Path(args[1]))
            compare(*map(Path,args))
