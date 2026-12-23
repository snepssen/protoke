"""Verify fixed word clocks, partial provenance, and deterministic replay."""
from itertools import pairwise
from pathlib import Path
import sys
from audit20 import E18,E19,baseline
from decoder20 import classify
from sound_inputs import R, W, read, save, digest


def inputs(out):
    used=[E18/'results.sha256',E19/'results.sha256',R/'runs/e17/results.sha256',
          R/'runs/e16/results.sha256',R/'runs/e10/continuity.pt',W/'primary.sha256']
    used+=sorted((R/'corpora/annotation-e3').glob('*/*annotations.json'))
    used+=sorted((R/'runs/e10/input').glob('*/sing/*.*'))
    used+=[R/f'runs/e12/{k:02}.npz' for k in range(1,9)]
    used+=[R/'runs/e10/slow.wav',R/'runs/e10/slow.npz']
    for k in ('03','04','07'):
        annotation=read(next((R/'corpora/annotation-e3').glob(k+'*/*annotations.json')))
        used.append(Path(annotation['sources']['lead']['path']))
    for case in ('birthday','interrupt'):
        for p in (R/f'runs/e11/{case}.lead.wav',R/f'runs/e11/{case}.clip.json'):
            if p.is_file():
                used.append(p)
    save(out/'inputs.json',{str(p.relative_to(R)):digest(p) for p in used})


def relation_fixture():
    class W:
        rate=48000
        by_id={1:dict(sound=dict(probability={'vowel':.61,'noise':.48})),
               2:dict(sound=dict(probability={'noise':.82}))}
    window=W()
    a=dict(start=1000,end=5000,occurrenceIds=[1],family='vowel')
    b=dict(start=1000,end=5000,occurrenceIds=[1],family='noise')
    assert classify(a,b,window,4000,4000)=='shared-coarticulation-hypothesis'
    assert classify(a,dict(b,family='vowel'),window,4000,4000)=='competing-claim'
    assert classify(a,dict(b,start=4600,end=8000,occurrenceIds=[2]),window,4000,4000)=='independent-overlap'


def verify(out):
    relation_fixture()
    prior=read(E19/'hierarchy.json')['clips']
    new=read(out/'adaptive.json')
    assert new['clock']=='integer master samples'
    assert sum(len(c['events']) for c in prior.values())==11420
    protected=read(out/'controls.json')['protectedReferenceMatches']
    assert sum(x['count'] for x in protected.values())==17
    for k,c in new['clips'].items():
        old=prior[k]
        data=read(E18/f'{k}.acoustic.json')
        assert c['masterRate']==old['masterRate']==data['rate']
        assert c['excerptOriginSample']==old['excerptOriginSample']==data['masterOffset']
        assert digest(E19/'hierarchy.json')==c['eventsReference']['sha256']
        assert len(c['words'])==len(old['words'])
        by_id={v['id']:v for v in old['events']}
        assert set(c['unassignedEventIds'])<=set(by_id)
        for previous,word in zip(old['words'],c['words']):
            p=word['publishedWord']
            assert previous['id']==word['id']
            assert [previous['startSample'],previous['endSample'],previous['manualLock']]==[
                p['startSample'],p['endSample'],p['manualLock']]
            accepted={q['sample'] for q in word['landmarks'] if q['accepted']}
            for g in word['phoneticPath']['groups']:
                clips=[by_id[i] for i in g['occurrenceIds']]
                if clips:
                    assert g['associatedSupport']==[min(v['startSample'] for v in clips),
                                                    max(v['endSample'] for v in clips)]
                else:
                    assert g['associatedSupport'] is None
            for cut in word['presentation']:
                assert p['startSample']<=cut['startSample']<=cut['endSample']<=p['endSample']
                assert cut['interpolation'] is None
                if cut['startKind']=='observed-internal':
                    assert cut['startSample'] in accepted
                if cut['endKind']=='observed-internal':
                    assert cut['endSample'] in accepted
            for left,right in pairwise(word['presentation']):
                assert left['endSample']==right['startSample']
    assert new['totals']['words']==1616
    assert len(read(out/'scenes.json'))==5
    assert baseline()['coverage']['supportedSoundGroups']==3
    print('Verified unchanged word samples, 11,420 independent candidates and observed-only internal cuts')


def compare(a,b):
    for p in a.glob('*.json'):
        if p.name.endswith('-cost.json') or p.name in ('ownership.json','size-sweep.json'):
            continue
        assert digest(p)==digest(b/p.name),p.name
    for p in ('ownership.json','size-sweep.json'):
        x,y=read(a/p),read(b/p)
        for result in (x,y):
            for song in result.values():
                if p=='size-sweep.json':
                    for policy in song.values():
                        del policy['seconds']
                else:
                    del song['prepSeconds']
        assert x==y,p
    for name in ('preview.html','RESULTS.md'):
        assert digest(a/name)==digest(b/name),name
    for p in (a/'figures').glob('*.png'):
        assert digest(p)==digest(b/'figures'/p.name),p.name
    print('Reproduced acoustic benchmarks, ownership paths, preview figures and immutable clocks')


if __name__=='__main__':
    args=sys.argv[1:]
    if args[0]=='freeze':
        inputs(Path(args[1]))
    else:
        verify(Path(args[0]))
        if len(args)>1:
            verify(Path(args[1]))
            compare(*map(Path,args))
