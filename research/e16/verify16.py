"""Post-inference regression checks. Optional cross-run comparison ignores wall clocks."""
from pathlib import Path
import sys
import numpy as np
from sound_inputs import read,ORIGINAL,digest,W
from states import targets


def verify(out):
    assert digest(ORIGINAL/'reviewed.json')==read(W/'lock.json')[str(ORIGINAL/'reviewed.json')]
    b=read(out/'benchmark.json')
    paths=read(out/'paths.json')
    rank=read(out/'rank.json')
    occurrences=read(out/'occurrences.json')
    links=read(out/'links.json')
    assert len(occurrences)==63
    assert b['state']['interval']['hits']==219
    assert b['state']['interval']['ref']==459
    assert rank['intact323']['scores']['hits']==164
    report=read(out/'recognition.json')
    assert report['joint']['state']['continuous']['correct']==59
    assert report['conditional']['continuous']['n']==175
    for original in read(ORIGINAL/'master.json'):
        k=original['clip']
        v=occurrences[k]
        assert original['offset']==v['masterOffset'] and original['rate']==v['rate']
        assert all(e['start']+v['masterOffset']==e['masterStart'] and
                   e['end']+v['masterOffset']==e['masterEnd'] for e in original['events'])
        with np.load(out/v['continuous']) as f,np.load(out/v['evidence']) as g:
            assert np.array_equal(f['samples'],g['samples'])
            assert np.array_equal(f['renewal'],g['state'])
            for x in (f['scores'],g['coherence']):
                assert x.shape==(len(f['samples']),5) and np.all((x>=0)&(x<=1))
        assert paths['state'][k]==[[e['start'],e['end']] for e in v['units']]
        assert all(0<=a<b<=v['frames'] for stream in paths.values() for a,b in stream[k])
        old=paths['E15add'][k]
        assert paths['stateAdd'][k][:len(old)]==old
        assert set(links['E15add'][k])<=set(links['stateAdd'][k])
        for budget,baseline in [(323,'E13'),(349,'E15add')]:
            for policy in ('intact','pool'):
                assert len(rank[policy+str(budget)]['paths'][k])==len(paths[baseline][k])
    for tag in ('E13','E15strict','E15add','stateAdd'):
        assert [62760,66360] in paths[tag]['T02']
    assert [56400,62400] in paths['state']['T02']
    assert '11' not in links['state']['T02'] and '11' in links['stateAdd']['T02']
    assert any(q['tokens']==['sentence','has'] for w in read(out/'language.json')['clips']['T02']['words']
               for q in w['options'])
    # Gaps remain unscored. An uncertain span cannot fill one.
    row=dict(sr=1000,t=np.arange(200))
    y,mask=targets(row,[dict(start=5,end=100,uncertain=False),dict(start=100,end=190,uncertain=True)])
    assert not mask[:5].any() and not mask[101:].any() and y[40,2] and not y[40,3]
    print('63 clocks, independent traces, matched budgets, additive preservation and T02 verified')


def compare(a,b):
    for p in a.rglob('*'):
        if not p.is_file() or p.name in ('cost.json','attribute-cost.json','throughput.json','results.sha256'):
            continue
        q=b/p.relative_to(a)
        if p.name=='controls.json':
            u,v=read(p),read(q)
            for run in (u,v):
                for info in run['passages'].values():
                    del info['secondPassSeconds']
            assert u==v
        elif p.suffix=='.npz':
            with np.load(p) as x,np.load(q) as y:
                assert x.files==y.files
                for field in x.files:
                    np.testing.assert_array_equal(x[field],y[field],err_msg=str(p))
        elif p.suffix=='.pt':
            import torch
            def load(path):
                return torch.load(path,weights_only=True)
            torch.testing.assert_close(load(p),load(q),rtol=0,atol=0)
        elif p.suffix in ('.json','.png'):
            assert digest(p)==digest(q),p
    print('Reproduced trace arrays, model weights, diagnostics, figures and benchmark outputs')


if __name__=='__main__':
    for p in sys.argv[1:]:
        verify(Path(p))
    if len(sys.argv)==3:
        compare(*map(Path,sys.argv[1:]))
