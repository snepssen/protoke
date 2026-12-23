"""Summarise measured outcomes and distinguish edge changes from new occurrences."""
from collections import Counter
from pathlib import Path
import sys
from confidence21 import ci
from sound_inputs import R, read, save


def changed_internal(rows,base,trial):
    official=[v for v in rows if v['condition']=='predicted']
    verdict=Counter()
    for r in official:
        newly_correct=False
        for axis,key in enumerate(('internalStart','internalEnd')):
            if not r[key]:
                continue
            g=r['reference'][axis]
            prev,new=r[base][axis],r[trial][axis]
            near=lambda p:p is not None and abs(p-g)<=.03*r['rate']
            verdict['correctedOrNewEdges']+=near(new) and not near(prev)
            verdict['correctEdgesLost']+=near(prev) and not near(new)
            newly_correct|=prev is None and near(new)
        verdict['groupsWithNewCorrectEdge']+=newly_correct
        if all(v is None for v in r[base]) and newly_correct:
            verdict['previouslyUnresolvedGroupsWithNewCorrectEdge']+=1
    return dict(verdict)


def identity_changes(x):
    before,after='isolated','context'
    p=lambda v,m:v['predictions'][m]==v['family']
    items=x['items']
    return dict(contextRepairs=sum(p(v,after) and not p(v,before) for v in items),
                newContextErrors=sum(p(v,before) and not p(v,after) for v in items))


def main(out):
    identity=read(out/'identity.json')
    adaptation=read(out/'adaptation.json')
    internal=read(out/'internal.json')
    songs=read(out/'decoder-songs.json')
    e20=read(R/'runs/e20/benchmark.json')
    c=read(out/'continuity.json')
    rank=internal['rankings']['predicted']
    paired={x:changed_internal(internal['rows'],'E20'+x,'combined'+x) for x in ('Broad','Protected')}
    e20_no=read(R/'runs/e20/controls.json')
    summary=dict(
        frozenWordTimings=dict(wordCount=1616,independentEvents=11420,
                             E13WorkAt100ms=201,nativeWorkAt100ms=240,
                             savedWordEdits=0,provenance='E20 and E19 frozen word evaluation'),
        identity={k:dict(**identity_changes(v),metrics=v['summary'],byRecording=v['perRecording'])
                  for k,v in identity['comparisons'].items()},
        transfer=internal['transfer'],
        adaptation=dict(metrics=adaptation['total'],enrolment=adaptation['enrolment'],
            fallback={k:dict(Counter(v['profiles'][k]['reason'] for v in adaptation['items']))
                      for k in ('sameSong','register','unrelated','oracle')}),
        timing=dict(byCondition=internal['byCondition'],frozenHistorical=e20['timing'],
                    predictedChanges=paired,
                    precisionIntervals30={k:ci(v['edges']['tolerances']['30']['hits'],v['edges']['n'])
                                    for k,v in internal['byCondition']['predicted'].items()}),
        hierarchy=dict(frozen=songs['frozen'],ablation=songs['ablation']),
        continuity=dict(digital=c['digital'],syntheticSustain=c['sustain'],crossed=c['crossed'],
                        naturalSustain=e20_no['realSustain'],passages=c['passages'],
                        constructedEnvelopeControls=c['constructedEnvelopeControls'],
                        recurrence={k:v for k,v in c['similarity'].items() if k!='comparisons'},
                        birthdays=e20_no['birthdays']),
        calibration=dict(crossfit=read(out/'confidence.json')['acousticBoundaryCrossfit'],
                         NUS=internal['rankings'],
                         predictedEqualCoverage={k:next(v for v in d['risk'] if v['predicted']==13)
                                                 for k,d in rank.items()}))
    save(out/'benchmark.json',summary)
    print('Summarised identity, continuity, timing, adaptation and confidence.')


if __name__=='__main__':
    main(Path(sys.argv[1]))
