"""Preservation checks, bounded raw replay and geometric ownership diagnostics."""
from collections import Counter
import resource
import sys
import time
from pathlib import Path
import numpy as np
import soundfile as sf
from acoustics18 import Models as AcousticModels, analyse as measure_occurrences
from audit20 import E18,E19,window_for
from continuity import Model,direct,measure
from decoder20 import CandidatePath,relation_index
from edges import adaptive
from evaluate18 import inputs
from sound_inputs import R, read, save
from states import make_row

E17=R/'runs/e17'


def span_overlap(x,y):
    return max(0,min(x[1],y[1])-max(x[0],y[0]))


def real_geometry(out,hier,adaptive):
    geometry={}
    source=inputs(E18)
    sequences=read(out/'ownership.json')
    for k,c in hier.items():
        w=source[k]
        rate,offset=c['masterRate'],c['excerptOriginSample']
        marks=w['official']
        ids={i:j for i,j in w['links']}
        sample_span={i:[round(m[q]*rate) for q in ('start','end')] for i,m in enumerate(marks)}
        events={e['id']:e for e in c['events']}
        paths={'E19':[(i,s) for i,v in enumerate(c['words']) for g in v['soundGroups'] for s in g['occurrenceIds']],
                'oneWord':[(i,s) for i,v in enumerate(adaptive[k]['words']) for g in v['phoneticPath']['groups']
                          for s in g['occurrenceIds']],
                'threeWords':[(i,s) for i,v in enumerate(adaptive[k]['words']) for g in v['phoneticPath']['groups']
                           for s in g['occurrenceIds']]}
        previous=sequences[k]
        one=set(paths['oneWord'])
        one.difference_update(tuple(p) for p in previous['addedAssociations'])
        one.update(tuple(p) for p in previous['removedAssociations'])
        paths['oneWord']=list(one)
        def where(claim):
            i, key=claim
            if i not in ids:
                return 'noReviewedWordMatch'
            j=ids[i]
            event=events[key]
            t=[event['startSample'],event['endSample']]
            duration=t[1]-t[0]
            direct=span_overlap(t,sample_span[j])/duration
            neighbour=max([span_overlap(t,sample_span[l])/duration for l in (j-1,j+1)
                            if l in sample_span]+[0])
            if neighbour>=.65 and neighbour-direct>.20:
                return 'nearerAdjacentReviewedWord'
            if direct>=.65:
                return 'compatibleReviewedWord'
            return 'ambiguousGeometry'
        def tally(seq):
            return Counter(where(a) for a in set(seq))
        _,window=window_for(k)
        bounds=[(word['startSample']-offset,word['endSample']-offset) for word in c['words']]
        frozen=[]
        for i,v in enumerate(c['words']):
            groups=[dict(family=g['family'],start=None if g['startSample'] is None else g['startSample']-offset,
                         end=None if g['endSample'] is None else g['endSample']-offset,
                         occurrenceIds=g['occurrenceIds']) for g in v['soundGroups']]
            frozen.append(CandidatePath({},groups,[],[],0.,'E19'))
        refs=relation_index(frozen,bounds,window)
        geometry[k]=dict(comparison={mode:tally(seq) for mode,seq in paths.items()},
                E19Relations=Counter(r['status'] for r in refs),
                changes=dict(removed=tally(set(paths['oneWord'])-set(paths['threeWords'])),
                             added=tally(set(paths['threeWords'])-set(paths['oneWord']))))
    save(out/'geometry.json',dict(qualification='Compatibility with reviewed word geometry. '
                              'A nearby word reference does not certify the corresponding phone or source.',
                              perSong=geometry))


def main(out):
    start=time.perf_counter()
    prev=read(E19/'controls.json')
    research=read(out/'adaptive.json')['clips']
    hier=read(E19/'hierarchy.json')['clips']
    real_geometry(out,hier,research)
    preserved={}
    known=read(E18/'nonlexical.json')['clips']
    for k,h in hier.items():
        clip=research[k]
        selected=set(clip['unassignedEventIds'])
        ids={e['id']:e for e in h['events']}
        assert set(ids) >= selected
        assert len(clip['words'])==len(h['words'])
        for a,b in zip(clip['words'],h['words']):
            assert a['publishedWord']==dict(startSample=b['startSample'],endSample=b['endSample'],
                                            manualLock=b['manualLock'])
        data=read(E18/f'{k}.acoustic.json')
        src={e['id']:e for e in data['candidates']}
        assert set(src)==set(ids)
        assert all(e['start']+data['masterOffset']==ids[i]['startSample'] and
                   e['end']+data['masterOffset']==ids[i]['endSample'] for i,e in src.items())
        if k not in known:
            continue
        by_span={(e['startSample']-data['masterOffset'],e['endSample']-data['masterOffset']):i
                 for i,e in ids.items()}
        selected_spans=list(known[k]['results']['independentProtected']['matches'].values())
        preserved[k]=dict(count=len(selected_spans),
                           stillUnassigned=sum(by_span[tuple(q)] in selected for q in selected_spans))
    assert sum(v['count'] for v in preserved.values())==17

    # Exercise raw local waveform analysis on existing birthday excerpts. No copied source media.
    raw={}
    performance={}
    models=AcousticModels()
    context=Model()
    for key in ('birthday','interrupt'):
        base=R/f'runs/e11/{key}.lead.wav'
        meta=R/f'runs/e11/{key}.clip.json'
        if not (base.is_file() and meta.is_file()):
            continue
        t=time.perf_counter()
        y,rate=sf.read(base,dtype='float32')
        if y.ndim>1:
            y=y.mean(1)
        samples,x,_=measure(y,rate)
        p=direct(x)
        z=context(x,p)
        row=make_row(dict(t=samples,x=x,p=p,z=z,a=adaptive(x,p,z),sr=rate,frames=len(y)))
        mid=time.perf_counter()
        ev,_=measure_occurrences(row,models)
        elapsed=time.perf_counter()-mid
        performance[key]=dict(audioSeconds=len(y)/rate,analysisSeconds=mid-t,
                              modelAndCandidatesSeconds=elapsed)
        raw[key]=dict(audioSeconds=len(y)/rate,candidates=len(ev['candidates']),protected=sum(u['selected'] for u in ev['candidates']),
            originSample=read(meta)['originSample'],masterRate=rate,
            note='Spelling-independent observations from the existing registered input lane.')
    save(out/'controls.json',dict(independentCandidateCount=11420,
        protectedReferenceMatches=preserved,digital=prev['digital'],
        syntheticSustain=prev['sustained'],realSustain=prev['realSustained'],
        cases=prev['cases'],birthdays=raw,
        qualification='E19 acoustic and restart evidence is unchanged. This pass does not retrain detection.'))
    save(out/'control-cost.json',dict(seconds=time.perf_counter()-start, raw=performance,
                                     peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__=='__main__':
    main(Path(sys.argv[1]))
