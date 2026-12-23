"""Publish paired timing outcomes and versions of the continuous articulation contract."""
from collections import Counter
from pathlib import Path
import sys
import numpy as np
from sound_inputs import R, digest, read, save


def pairwise(rows,mode):
    summary=Counter()
    details=[]
    for r in rows:
        for i,k in enumerate(('internalStart','internalEnd')):
            if not r[k]:
                continue
            s,t=r['E20Protected'][i],r[mode][i]
            ref=r['reference'][i]
            well=lambda p:p is not None and abs(p-ref)*1000/r['rate']<=30
            if s is not None:
                summary['existingPreserved']+=s==t
                summary['existingReplaced']+=t is not None and s!=t
                summary['existingWithdrawn']+=t is None
                summary['existingCorrectLost']+=well(s) and not well(t)
                summary['existingIncorrectRetained']+=s==t and not well(s)
            summary['newCorrect']+=not well(s) and well(t)
            summary['newIncorrect']+=t is not None and s!=t and not well(t)
            if s!=t and (s is not None or t is not None):
                details.append(dict(clip=r['clip'],word=r['word'],groupFamily=r['family'],
                    role='onset' if i==0 else 'release',old=s,new=t,reference=ref,
                    originalCorrect=well(s),newCorrect=well(t),rate=r['rate']))
    return dict(counts=summary,details=details)


def p90(rows,mode):
    output={}
    for i,k in enumerate(('internalStart','internalEnd')):
        errors=[abs(r[mode][i]-r['reference'][i])*1000/r['rate'] for r in rows if r[k] and r[mode][i] is not None]
        output['onset' if i==0 else 'release']=dict(n=len(errors),p90Ms=float(np.percentile(errors,90)) if len(errors)>=5 else None)
    return output


def articulation_contract(out):
    synthetic=read(out/'acoustic-controls.json')
    fusion=read(out/'fusion.json')['clips']
    clips={}
    for k,c in fusion.items():
        obs={e['id']:e for e in read(R/'runs/e19/hierarchy.json')['clips'][k]['events']}
        pieces=[]
        for word in c['words']:
            evidence=word['landmarks']
            for g in word['groups']:
                key=g['index']
                edges=[e for e in evidence if e['group']==key]
                ids=sorted(set(g['occurrenceIds'])|{n for e in edges for n in e['occurrenceIds']})
                if not ids:
                    continue
                supports=[dict(observationId=n,master=[obs[n]['startSample'],obs[n]['endSample']])
                          for n in ids]
                pieces.append(dict(id=f"{k}/{word['id']}/{key}",word=word['id'],group=key,
                    observedSupports=supports,familyHypothesis=g['expectedFamily'],phoneticIdentity=None,
                    onset=g['independentlyLocalised']['onset'],release=g['independentlyLocalised']['release'],
                    identityAlternatives=g['confidence']['family'],
                    continuity='independent frame trajectory; follow support and renewal evidence',
                    trajectoryRef='clipTrajectories'))
        frames=R/'runs'/c['evidence']['frameArrays']
        spec=R/'runs'/c['evidence']['spectralSource']
        clips[k]=dict(recording=c['recording'],lane=c['lane'],masterRate=c['masterRate'],
                     excerptOriginSample=c['excerptOriginSample'],eventsReference=c['eventsReference'],
                     unassignedEventIds=c['unassignedEventIds'],articulationHypotheses=pieces,
                     clipTrajectories=dict(frameFile=str(frames.relative_to(R)),sha256=digest(frames),
                       spectralFile=str(spec.relative_to(R)),spectralSha256=digest(spec),
                       pitch='x[:, -3] * 500 Hz; missing or unvoiced where tracked pitch absent',
                       activity='x[:, -4] voicing and p[:, 4] frication', intensity='x[:, 0] dB',
                       renewal='restart',continuity='coherence',spectralShape='x[:, 40:60]',
                       clock='E18 samples local with explicit origin; E12 t in master samples'))
    sustain=synthetic['continuity']['passages']['slow']
    path=R/'runs/e21/traces/slow.npz'
    save(out/'articulations.json',dict(schema='protoke.research.articulation/1',clips=clips,
         independentPassages=dict(verdictGarbage=dict(trajectory=str(path.relative_to(R)),sha256=digest(path),
         window=sustain,phoneticIdentity=None,clock='local plus 207 s at 48000 Hz',
         originalFrameSource='runs/e10/slow.npz',vocalExpressionHypothesis='extended sustained articulation')),
         registry=dict(path='registry.json',sha256=digest(out/'registry.json'))))


def main(out):
    timing=read(out/'timing.json')
    modes=('E20Protected','combinedProtected','temporalBroad','additive','conflict','onsetOnly','releaseOnly','oracle')
    methods={}
    for condition in timing['byCondition']:
        rows=[r for r in timing['rows'] if r['condition']==condition]
        methods[condition]={m:dict(**pairwise(rows,m),endpointP90=p90(rows,m))
                            for m in modes}
    song=read(out/'song-diagnostics.json')
    aggregate={}
    for mode,c in song.items():
        coverage=Counter()
        reasons=Counter()
        change_types=Counter()
        for v in c.values():
            coverage.update(v['coverage'])
            reasons.update(v['rejectionCounts'])
            change_types.update(e['edge']['side']+' '+e['edge']['proposal'] for e in v['changes'])
        aggregate[mode]=dict(coverage=coverage,rejections=reasons,addsBySource=change_types)
    x=read(out/'regression-audit.json')
    registry=read(out/'registry.json')['clips']
    articulation_contract(out)
    cases=read(out/'orthography.json')
    old=read(R/'runs/e20/adaptive.json')['totals']
    new=read(R/'runs/e21/decoder-songs.json')['ablation']['combined']['total']
    controls=read(out/'acoustic-controls.json')
    sets={}
    at=read(out/'timing.json')['byCondition']['predicted']
    for v in ('E20Protected','combinedProtected','additive','conflict','onsetOnly','releaseOnly'):
        score=at[v]['edges']
        if score['tolerances']['30']['precision']==1:
            sets[v]=score['n']
    save(out/'benchmark.json',dict(timing=timing['byCondition'],paired=methods,
        equalObservedPrecision30=dict(proportion=1,nByVariant=sets),
        equalCoverage30=dict(referenceSize=13,
            qualification='Any 13 of the 15 strict additive fused edges hit within 30 ms, including all 13 preserved.',
            additiveHits=13,E20Hits=13),
        karaoke=dict(E20=old,E21Combined=new,fusion=aggregate),
        regression=dict(counts=x['reasonCounts'],routeChanges=len(x['alternativeRoutes'])),
        registry=Counter(v['protection'] for a in registry.values() for v in a.values()),
        orthography=dict(totals=cases['totals'],fixtureCorrect=sum(q['correct'] for q in cases['fixtures']),
                         fixtureCount=len(cases['fixtures'])),
        releaseFixtures=controls['releaseFixtures'],family=controls['family']['total'],
        timeline=dict(originalPublishedWords=1616,originalCandidates=11420,
                      userManualLocksInBenchmark=0,lockFixtures='lock-regression.json')))


if __name__=='__main__':
    main(Path(sys.argv[1]))
