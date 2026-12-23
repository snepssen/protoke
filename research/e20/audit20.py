"""Reproduce E19's eligibility decisions before testing new ownership rules."""
from collections import Counter
from pathlib import Path
import sys
import time
import numpy as np
from continuity import context
from evaluate18 import inputs
from groups19 import Evidence, Window
from hierarchy19 import ordered, route_for, eligible
from sound_inputs import R, read, save

E19 = R/'runs/e19'
E18 = R/'runs/e18'
EXPECTED = [31,18,31,31,29,28,17,20]


def window_for(k):
    audio = read(E18/f'{k}.acoustic.json')
    with np.load(E18/f'{k}.evidence.npz') as data, np.load(R/f'runs/e12/{k}.npz') as raw:
        ev = Evidence(data['samples'],raw['x'],raw['p'],data['coherence'],data['curves'],
                      data['scores'],data['restart'],raw['lead'],raw['back'],context(raw['x'])[:,30:40])
    w = Window(audio['candidates'],audio['rate'],audio['frames'],ev)
    return audio,w


def bounds_for(sequence,rate,frames):
    for i,(a,b) in enumerate(sequence):
        early = sequence[i-1,0]+.025*rate if i else 0
        late = sequence[i+1,1]-.025*rate if i+1<len(sequence) else frames
        yield int(a),int(b),(early,late)


def baseline():
    old = read(E19/'benchmark.json')
    check = old['internal']['byCondition']
    assert [v['Bjoint']['edges']['30']['hits'] for v in (check[k] for k in ('reference','predicted','early20','late20','early60','late60','early100','late100'))]==EXPECTED
    assert [check['predicted']['Bjoint'][p] for p in ('referenceEdges','predictedEdges')]==[44,24]
    fixed = old['word']['coverage']['total']
    assert [fixed[k] for k in ('wordCount','occurrenceCount','strictLinkedGroups',
        'flexibleLinkedGroups','flexibleOutsideWord','supportedSoundGroups')]==[1616,11420,1276,1978,1044,3]
    assert fixed.get('supportedSyllables',0)==0
    assert old['word']['splits']['evaluation']['B']['timing']['100']['work']==240
    assert sum(v['fullyPreserved'] for v in old['controls']['preservation'].values())==17
    return dict(internal=check,coverage=fixed,wordEvaluationWork=240)


def location(q, word, neighbours, w, event, gold, nearby_gold):
    """Geometry describes evidence for an explanation without asserting its cause."""
    a,b = word
    c,d = q['start'],q['end']
    obs = w.evidence.snapshot((c+d)/2,w.rate)
    relation = []
    overlap = max([max(0,min(d,g)-max(c,f)) for f,g in neighbours]+[0])
    has_other = bool(overlap > .012*w.rate)
    if has_other:
        relation.append('overlapWithAdjacentPrior')
    if event['associationWordIds'] and len(event['associationWordIds'])>1:
        relation.append('contestedCandidate')
    if d-c>max((b-a)*1.5,.20*w.rate):
        relation.append('longRelativeToWord')
    if obs['coherence50']>=.78 and obs['restart']<.2:
        relation.append('sustainedContinuity')
    if obs['restart']>=.32:
        relation.append('restartEvidence')
    if obs['levelChangeDb']<-5 and obs['restart']<.20:
        relation.append('decayTailCue')
    if obs['leadMinusBackingDb'] is not None and obs['leadMinusBackingDb']<-6 and obs['voicing']<.25:
        relation.append('possibleLeakage')
    if gold:
        s,t=gold
        tolerance = .030*w.rate
        if s-tolerance<=c<d<=t+tolerance:
            relation.append('compatibleWithReviewedWord')
        if any(f-tolerance<=c<d<=g+tolerance for f,g in nearby_gold):
            relation.append('compatibleWithAdjacentReviewedWord')
    if not relation:
        relation.append('unresolved')
    return relation


def main(out):
    start_time = time.perf_counter()
    reproduced = baseline()
    previous = read(E19/'hierarchy.json')['clips']
    source = inputs(E18)
    audit, outside = {},[]
    masks, scores = Counter(), Counter()
    single, diagnostic_totals = Counter(),Counter()
    for key,clip in previous.items():
        audio,w = window_for(key)
        rate,offset = audio['rate'],audio['masterOffset']
        words = clip['words']
        alignment = source[key]['pipeline']
        seq = np.array([[u['startSample']-offset,u['endSample']-offset] for u in words])
        prior = {i:j for i,j in source[key]['links']}
        ref = source[key]['official']
        def gold(i):
            return [round(ref[prior[i]][k]*rate)-offset for k in ('start','end')] if i in prior else None
        events = {e['id']:e for e in clip['events']}
        lists = []
        for i,(a,b,limits) in enumerate(bounds_for(seq,rate,w.frames)):
            v=words[i]
            lattice=alignment['pronunciations'][i]['lattice']
            route,diagnostic,_ = route_for(lattice,w,a,b,limits) if b>a else (
                    dict(kind='unresolved',text=None),dict(joint=[],agreement=[],anchorIndex=None),[])
            path,agree = diagnostic['joint'],diagnostic['agreement']
            expected = v['soundGroups']
            assert [(q['occurrenceIds'],q['startSample'],q['endSample']) for q in expected] == [
                (q['occurrenceIds'],None if q['start'] is None else q['start']+offset,
                 None if q['end'] is None else q['end']+offset) for q in path]
            timed = [q for q in path if q['start'] is not None]
            missing = len(timed)!=len(path) or not path
            shared=set(v['sharedOccurrenceIds'])
            failures = dict(noMultipleGroups=len(path)<2,missingGroup=missing,
                onsetConfidence=any(q['startConfidence']<.39 for q in timed),
                releaseConfidence=any(q['endConfidence']<.39 for q in timed),
                contested=bool(shared),outsideWord=any(q['start']<a or q['end']>b for q in timed),
                directionalDisagreement=any(q['occurrenceIds']!=p['occurrenceIds']
                                           for q,p in zip(path,agree) if q['occurrenceIds']),
                invalidOrder=not ordered(timed))
            ok = not any(failures.values())
            assert ok==v['supportedSoundGroups'], (key,i,failures)
            low_family = []
            for q in timed:
                for eid in q['occurrenceIds']:
                    probs = events[eid]['familyScores']
                    if probs.get(q['family'],0)+.10<max(probs.values()):
                        low_family.append(eid)
            flags = dict(unresolvedFamily=any(q['family']=='unknown' for q in path),
                      incompleteSyllables=sum(q['family']=='vowel' for q in path)>1 and not v['supportedSyllables'],
                      pronunciationAlternative=route['kind'] not in ('recognised','supplied'),
                      weakFamilyAgainstAlternative=bool(low_family))
            for q in timed:
                out_of = q['start']<a or q['end']>b
                g=gold(i)
                other=[gold(j) for j in (i-1,i+1) if j in prior]
                neighbours=[seq[j] for j in (i-1,i+1) if 0<=j<len(seq)]
                explanation=location(q,(a,b),neighbours,w,events[q['occurrenceIds'][0]],g,other)
                if out_of:
                    outside.append(dict(clip=key,wordIndex=i,token=v['text'],family=q['family'],
                        masterSupport=[q['start']+offset,q['end']+offset],
                        printed=[a+offset,b+offset],matchedReference=bool(g),flags=explanation,
                        occurrenceIds=q['occurrenceIds']))
                for x in ('decayTailCue','possibleLeakage','restartEvidence','sustainedContinuity'):
                    if x in explanation:
                        flags[x]=True
            for l,r in zip(path,path[1:]):
                if l['start'] is None or r['start'] is None or l['family']!=r['family']:
                    continue
                snap=w.evidence.snapshot((l['end']+r['start'])/2,rate)
                if snap['coherence50']>=.78 and snap['restart']<.2:
                    flags['possibleSustainedFragmentation']=True
            violated=sorted(k for k,flag in failures.items() if flag)
            masks['+'.join(violated) if violated else 'eligible']+=1
            scores.update(violated)
            if len(violated)==1:
                single.update(violated)
            diagnostic_totals.update(k for k,flag in flags.items() if flag)
            usable = [j for j,(u,p) in enumerate(zip(path,agree))
                      if eligible(u,p,a,b) and not shared.intersection(u['occurrenceIds'])]
            lists.append(dict(word=i,token=v['text'],failure=failures,diagnostic=flags,
                              compatibleSingleGroups=usable,groupCount=len(path)))
        audit[key]=lists
        print('Audited',key,len(lists),flush=True)
    total=sum(masks.values())
    assert total==1616 and masks['eligible']==3 and len(outside)==1044
    save(out/'baseline.json',reproduced)
    save(out/'eligibility-audit.json',dict(total=total,eligible=masks['eligible'],single=sum(single.values()),
        multiple=total-masks['eligible']-sum(single.values()),criteria=scores,singleByCriterion=single,
        combinations=masks,diagnosticFlags=diagnostic_totals,perWord=audit,
        outside=dict(total=len(outside),categories=Counter(flag for row in outside for flag in row['flags']),
                     wordReferenceCoverage=sum(p['matchedReference'] for p in outside),rows=outside)))
    save(out/'audit-cost.json',dict(seconds=time.perf_counter()-start_time))
    print(dict(scores),dict(single),len(outside),flush=True)


if __name__=='__main__':
    main(Path(sys.argv[1]))
