"""Evaluate partial edges and competing claims on phone-labelled singing."""
from collections import Counter, defaultdict
from pathlib import Path
import os
import resource
import sys
import time
import numpy as np
from sound_inputs import R,read,save
os.environ['E10_DIR']=str(R/'runs/e10')
from acoustics18 import Models, analyse as acoustic
from continuity import Model,direct,inputs,measure
from decoder20 import (ROUNDS,CandidatePath,edge_eligibility,relation_index,solve,word_catalog)
from edges import adaptive
from groups19 import Evidence,Window,analyse,group_options,joint,anchor_for,restrict,directional
from internal18 import ref_groups
from lattice18 import routes
from states import make_row

E19=R/'runs/e19'


def known_catalog(w,groups,a,b):
    route=dict(text=None,kind='recognised',groups=groups,penalty=0.)
    return word_catalog(w,[route],a,b)


def metrics(items,tag,internal_only=True):
    errors=[[],[]]
    refs=[0,0]
    by_family=defaultdict(Counter)
    paired=[]
    for p in items:
        expected=p['reference']
        proposal=p[tag]
        family=by_family[p['family']]
        if None not in proposal:
            paired.append(max(abs(a-b)*1000/p['rate'] for a,b in zip(proposal,expected)))
        for i,k in enumerate(('internalStart','internalEnd')):
            if internal_only and not p[k]:
                continue
            refs[i]+=1
            family['reference']+=1
            if proposal[i] is not None:
                error=abs(proposal[i]-expected[i])*1000/p['rate']
                errors[i].append(error)
                family['predicted']+=1
                family['hit30']+=error<=30
    def stats(x,n):
        return dict(n=len(x),reference=n,abstentions=n-len(x),
            coverage=len(x)/max(1,n),medianMs=float(np.median(x)) if x else None,
            p95Ms=float(np.percentile(x,95)) if x else None,
            tolerances={q:dict(hits=sum(t<=q for t in x),
                precision=sum(t<=q for t in x)/max(1,len(x)),
                recall=sum(t<=q for t in x)/max(1,n)) for q in (20,30,50)})
    return dict(edges=stats(sum(errors,[]),sum(refs)),onsets=stats(errors[0],refs[0]),
                releases=stats(errors[1],refs[1]),intervals=stats(paired,len(items)),families=by_family)


def controlled_claims(window,phrase):
    """Use natural adjacent family groups, partitioned into two known clusters."""
    sr=window.rate
    target=phrase['reference']
    mid=len(target)//2
    border=target[mid][1]
    raw=[(target[0][1],target[mid-1][2]),(target[mid][1],target[-1][2])]
    # Fixed ±45 ms crossed outer priors encourage a competing claim at the junction.
    bounds=[(raw[0][0],min(window.frames,raw[0][1]+round(.045*sr))),
            (max(0,raw[1][0]-round(.045*sr)),raw[1][1])]
    groups=[[(p[0],()) for p in target[:mid]],[(p[0],()) for p in target[mid:]]]
    catalogs=[known_catalog(window,g,*b) for b,g in zip(bounds,groups)]
    modes={}
    for size in (1,3):
        best,_=solve(catalogs,bounds,window,size)
        relations=relation_index(best,bounds,window)
        rows=[]
        for i,p in enumerate(best):
            contra=target[:mid] if i==0 else target[mid:]
            for j,(g,truth) in enumerate(zip(p.groups,contra)):
                q=[g['start'],g['end']]
                placed=None not in q
                correct=placed and max(abs(x-y) for x,y in zip(q,truth[1:]))<=.03*sr
                centre=(q[0]+q[1])/2 if placed else None
                wrong=placed and (centre>border+.02*sr if i==0 else centre<border-.02*sr)
                rows.append(dict(cluster=i,index=j,family=truth[0],reference=truth[1:],
                                 hypothesis=q,ids=g['occurrenceIds'],placed=placed,
                                 correct=correct,wrongAdjacent=wrong))
        modes[size]=dict(groups=rows,relations=relations)
    return dict(clip=phrase['clip'],rate=sr,clusterPrior=bounds,referenceBoundary=border,paths=modes)



def same_family_pressure(c,w):
    """Known repeated voiced groups with intentionally confusable outer priors."""
    labelled = ref_groups([(a/c.sr,b/c.sr,p) for a,b,p in c.events
                 if a>=0 and b<=len(c.x)],c.sr)
    recent = {}
    out = []
    for group in labelled:
        family,a,b = group
        prior = recent.get(family)
        recent[family] = group
        if family not in ('vowel','nasal') or prior is None:
            continue
        _,left,release = prior
        if not (0 <= a-release <= .115*c.sr and
                .03*c.sr <= release-left <= .36*c.sr and .03*c.sr <= b-a <= .36*c.sr):
            continue
        border = (release+a)//2
        bounds=[(left,release),(left,release)]
        catalogs=[known_catalog(w,[(family,())],*epoch) for epoch in bounds]
        by_mode={}
        for size in (1,3):
            path,_ = solve(catalogs,bounds,w,size)
            compared=[]
            for i,(decoded,expected) in enumerate(zip(path,[prior,group])):
                answer=decoded.groups[0]
                proposal=[answer['start'],answer['end']]
                placed=None not in proposal
                both=placed and max(abs(x-y) for x,y in zip(proposal,expected[1:]))<=.03*c.sr
                mid=sum(proposal)/2 if placed else None
                captured=placed and (mid>border+.015*c.sr if i==0 else mid<border-.015*c.sr)
                compared.append(dict(reference=expected[1:],hypothesis=proposal,placed=placed,
                                     both30=both,falseAdjacent=captured,ids=answer['occurrenceIds']))
            by_mode[size]=dict(groups=compared,relations=relation_index(path,bounds,w))
        out.append(dict(clip=c.name,rate=c.sr,family=family,outer=bounds,paths=by_mode))
        if len(out)==2:
            break
    return out


def pressure_summary(records):
    result=defaultdict(Counter)
    for record in records:
        for i,v in record['paths'].items():
            result[i].update(reference=2, predicted=sum(x['placed'] for x in v['groups']),
                both30=sum(x['both30'] for x in v['groups']),
                falseAdjacent=sum(x['falseAdjacent'] for x in v['groups']),
                conflicts=sum(x['status']=='competing-claim' for x in v['relations']))
        prev,active=[record['paths'][i]['groups'] for i in (1,3)]
        result[3].update(lostCorrect=sum(x['both30'] and not y['both30'] for x,y in zip(prev,active)),
            gainedCorrect=sum(y['both30'] and not x['both30'] for x,y in zip(prev,active)))
    return result

def main(out):
    start=time.perf_counter()
    old=read(E19/'internal.json')
    phrase_refs=defaultdict(list)
    for r in read(E19/'landmarks.json'):
        if r['shiftMs']==0:
            phrase_refs[r['clip']].append(r)
    by_clip=defaultdict(list)
    for row in old['rows']:
        by_clip[row['clip']].append(row)
    models=Models()
    continuity=Model()
    items=[]
    control=[]
    pressure=[]
    for c in inputs('hold'):
        if c.name not in by_clip and c.name not in phrase_refs:
            continue
        t,x,_=measure(c.x,c.sr)
        p=direct(x)
        row=make_row(dict(t=t,x=x,p=p,z=continuity(x,p),a=None,sr=c.sr,frames=len(c.x)))
        row['a']=adaptive(x,p,row['z'])
        store,data=acoustic(row,models)
        w=Window(store['candidates'],c.sr,len(c.x),
                 Evidence(t,x,p,data['coherence'],data['curves'],data['scores'],data['restart']))
        pressure.extend(same_family_pressure(c,w))
        bundles=defaultdict(list)
        for item in by_clip[c.name]:
            bundles[item['wordId'],item['condition']].append(item)
        for (_,condition),block in bundles.items():
            wname=block[0]['word']
            a,b=block[0]['outer']
            gs=routes(wname.replace('|',''))[0]['groups']
            assert len(gs)==len(block)
            cache=group_options(gs,w,a,b)
            at=anchor_for(cache,a,b)
            anchor_opts=restrict(cache,at,w.rate)
            _, free=joint(gs,cache,w.rate)
            _, held=joint(gs,anchor_opts,w.rate)
            forward=directional(gs,anchor_opts,w.rate)
            backward=directional(gs,anchor_opts,w.rate,reverse=True)
            assert all([q['start'],q['end']]==p['Bjoint'] for q,p in zip(held,block))
            e19route=dict(kind='recognised',groups=gs)
            lite=CandidatePath(e19route,held,forward,backward,0.,'E19 shared inspection')
            gate=edge_eligibility(lite,[a,b],w,set(),0)
            for i,(r,f) in enumerate(zip(block,free)):
                cuts={q['side']:q for q in gate if q['group']==i and q['accepted']}
                pick={key:(cuts[key]['sample'] if key in cuts else None) for key in ('onset','release')}
                outrow=dict(**r,unanchored=[f['start'],f['end']],
                     partial=[pick['onset'],pick['release']],testedAnchorIndex=at[0])
                items.append(outrow)
        for r in phrase_refs[c.name]:
            control.append(controlled_claims(w,r))
    assert len(items)==len(old['rows'])
    keys=('A','Bforward','Bbackward','Bjoint','Bagreement','unanchored','partial')
    cases={}
    take={}
    for cond in old['byCondition']:
        selected=[x for x in items if x['condition']==cond]
        cases[cond]={tag:metrics(selected,tag) for tag in keys}
        frozen=old['byCondition'][cond]
        for tag in ('A','Bjoint'):
            assert cases[cond][tag]['edges']['tolerances'][30]['hits']==frozen[tag]['edges']['30']['hits']
            assert cases[cond][tag]['edges']['reference']==frozen[tag]['referenceEdges']
    for k in sorted({x['clip'].split(':')[0] for x in items}):
        rows=[x for x in items if x['clip'].startswith(k+':') and x['condition']=='predicted']
        take[k]={tag:metrics(rows,tag) for tag in ('A','Bjoint','partial')}
    totals=defaultdict(Counter)
    for case in control:
        for size in (1,3):
            r=case['paths'][size]
            totals[size].update(reference=len(r['groups']),groups=sum(q['placed'] for q in r['groups']),
                both30=sum(q['correct'] for q in r['groups']),falseAdjacent=sum(q['wrongAdjacent'] for q in r['groups']),
                conflicts=sum(q['status']=='competing-claim' for q in r['relations']),
                otherOverlap=sum(q['status']!='competing-claim' for q in r['relations']))
        prev,active=[case['paths'][i]['groups'] for i in (1,3)]
        totals[3].update(lostCorrect=sum(x['correct'] and not y['correct'] for x,y in zip(prev,active)),
            gainedCorrect=sum(y['correct'] and not x['correct'] for x,y in zip(prev,active)))
    save(out/'internal.json',dict(byCondition=cases,byTake=take,rows=items,
        pressure=dict(summary=pressure_summary(pressure), windows=pressure),
        controls=dict(summary=totals,windows=control,qualification='Known families partitioned at a phone boundary. '
             'Outer cluster priors overlap by design. Score only this controlled association problem.')))
    save(out/'internal-cost.json',dict(seconds=time.perf_counter()-start,
                                      peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Internal benchmark',len(items),'group-condition rows;',len(control),'ownership controls',flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
