"""Bounded competition among pronunciation paths over an immutable acoustic pool."""
from dataclasses import dataclass
import numpy as np
from groups19 import (anchor_for, directional, group_options, joint, null_link, restrict)

BEAM = 12
ROUNDS = (1, 3, 5)
EDGE_FLOOR = .39
PROXIMITY_MS = 100


@dataclass
class CandidatePath:
    route: dict
    groups: list
    forward: list
    backward: list
    score: float
    label: str


def overlaps(a,b):
    if a['start'] is None or b['start'] is None:
        return 0
    return max(0,min(a['end'],b['end'])-max(a['start'],b['start']))


def fitted_score(groups,route,left,right):
    width=max(1,right-left)
    costs=[]
    for q in groups:
        if q['start'] is None:
            costs.append(-.24)
            continue
        overlap=max(0,min(q['end'],right)-max(q['start'],left))
        extent=max(1,q['end']-q['start'])
        costs.append(q['utility']-.12*(1-overlap/extent)-.03*max(0, extent/width-1))
    return float(sum(costs)/max(1,len(groups))-route['penalty'])


def word_catalog(window,lattice,start,end,limits=None,selected_kind=None):
    """Reuse the E19 geometry. Keep a few distinct paths, including partial ones."""
    options=[]
    if end<=start:
        lattice=[]
    useful = [r for r in lattice if r['groups'] and
              (r['kind'] in {'recognised',selected_kind,'supplied'} or r['kind'].startswith('reduction'))]
    for r in useful[:3]:
        gs=r['groups']
        cache=group_options(gs,window,start,end,limits,PROXIMITY_MS)
        fixed=restrict(cache,anchor_for(cache,start,end),window.rate)
        forward=directional(gs,fixed,window.rate)
        backward=directional(gs,fixed,window.rate,reverse=True)
        _, best=joint(gs,fixed,window.rate)
        _, free=joint(gs,cache,window.rate)
        kinds=[('joint',best),('unanchored',free),('forward',forward),('backward',backward)]
        if r==useful[0] or r['kind']==selected_kind:
            # Drop observed groups independently so a conflicting edge does not invalidate
            # the other landmarks in the word. Re-decode around alternate observations.
            for j,g in enumerate(best):
                if not g['occurrenceIds']:
                    continue
                dropped=[*best]
                dropped[j]=null_link(gs[j],g['occurrenceIds'])
                kinds.append(('partial',dropped))
                altered=[*cache]
                ids=set(g['occurrenceIds'])
                altered[j]=[p for p in cache[j] if ids.isdisjoint(p['occurrenceIds'])]
                _,alternate=joint(gs,altered,window.rate)
                kinds.append(('alternate',alternate))
        for kind,sequence in kinds:
            options.append(CandidatePath(r,sequence,forward,backward,fitted_score(sequence,r,start,end),kind))
    canonical=useful[0] if useful else dict(kind='unresolved',text=None,groups=[],penalty=0.)
    blank=[null_link(q) for q in canonical['groups']]
    null=CandidatePath(canonical,blank,blank,blank,-.24,'unresolved')
    seen=set()
    keep=[]
    for p in sorted(options,key=lambda q:-q.score):
        ids=tuple(tuple(q['occurrenceIds']) for q in p.groups)
        if not any(ids) or (p.route['kind'],ids) in seen:
            continue
        seen.add((p.route['kind'],ids))
        keep.append(p)
        if len(keep)>=10:
            break
    return keep+[null]


def classify(a,b,w,left_end,right_start):
    shared=bool(set(a['occurrenceIds']) & set(b['occurrenceIds']))
    n=overlaps(a,b)
    if not shared and n==0:
        return None
    da,db=a['end']-a['start'],b['end']-b['start']
    rate=w.rate
    fractional=n/max(1,min(da,db))
    mismatch=a['family']!=b['family']
    # Small time overlap between distinct observations is admissible.
    if not shared and (fractional<.38 or n<=.020*rate):
        return 'independent-overlap'
    uv=set(a['occurrenceIds'])|set(b['occurrenceIds'])
    junction=(left_end+right_start)/2
    coarticulation=abs(max(a['start'],b['start'])-junction)<=.068*rate
    mixed={a['family'],b['family']} in ({'vowel','noise'},{'vowel','nasal'},{'nasal','noise'})
    dual=mixed and any(min(w.by_id[i]['sound']['probability'].get(k,0) for k in
                           (a['family'],b['family']))>=.37 for i in uv)
    if coarticulation and mismatch and dual and max(da,db)<=.24*rate:
        return 'shared-coarticulation-hypothesis'
    if not shared and fractional<.76 and coarticulation and a['family']==b['family']:
        index=w.evidence.ix(b['start'])
        if w.evidence.restart[index]>=.34 and b['start']-a['start']>=.032*rate:
            return 'renewed-overlap-hypothesis'
    return 'competing-claim'


def compare_paths(first,second,w,ends,starts):
    relations=[]
    last_index=len(first.groups)-1
    for i,a in enumerate(first.groups):
        if not a['occurrenceIds']:
            continue
        for j,b in enumerate(second.groups):
            if not b['occurrenceIds']:
                continue
            status=classify(a,b,w,ends,starts)
            if status=='shared-coarticulation-hypothesis' and not (i==last_index and j==0):
                status='competing-claim'
            if status:
                relations.append((i,j,status))
    return relations


def solve(catalogs,bounds,window,neighbourhood):
    """Beam scores use only the last N-1 words. Distinct overlap survives."""
    beam=[(0.,())]
    pair_cache={}
    for i,catalog in enumerate(catalogs):
        next_beam=[]
        for score,path in beam:
            for j,q in enumerate(catalog):
                loss=0.
                for k in range(max(0,i-neighbourhood+1),i):
                    args=(k,path[k],i,j)
                    if args not in pair_cache:
                        r=compare_paths(catalogs[k][path[k]],q,window,bounds[k][1],bounds[i][0])
                        pair_cache[args]=sum(.75 if t=='competing-claim' else
                                              .10 if t=='shared-coarticulation-hypothesis' else 0
                                              for _,_,t in r)
                    loss+=pair_cache[args]
                next_beam.append((score+q.score-loss,path+(j,)))
        beam=sorted(next_beam,key=lambda x:(-x[0],x[1]))[:BEAM]
    score,ids=beam[0]
    return [c[j] for c,j in zip(catalogs,ids)],score


def relation_index(path,bounds,w,horizon=5):
    rows=[]
    for i,first in enumerate(path):
        for j in range(i+1,min(i+horizon,len(path))):
            for a,b,key in compare_paths(first,path[j],w,bounds[i][1],bounds[j][0]):
                rows.append(dict(leftWord=i,rightWord=j,leftGroup=a,rightGroup=b,status=key,
                    leftIds=first.groups[a]['occurrenceIds'],rightIds=path[j].groups[b]['occurrenceIds']))
    return rows


def edge_eligibility(path, bounds, w, contested, word_index, offset=0):
    """Apply the historical support floor per edge and retain separate claims."""
    a,b=bounds
    links=[]
    tolerance=.010*w.rate
    for i,q in enumerate(path.groups):
        f,h=path.forward[i],path.backward[i]
        for j,(k,conf) in enumerate((('start','startConfidence'),('end','endConfidence'))):
            s=q[k]
            if s is None:
                continue
            internal=i>0 if j==0 else i+1<len(path.groups)
            support=internal and a+.012*w.rate<=s<=b-.012*w.rate
            agreement=all(x[k] is not None and abs(x[k]-s)<=tolerance for x in (f,h))
            claim=(word_index,i) not in contested
            family=max([w.by_id[t]['sound']['probability'].get(q['family'],0.) for t in
                        q['occurrenceIds']]+[0])
            thresholds=q[conf]>=EDGE_FLOOR
            timelocal=support and agreement and thresholds
            accepted=bool(timelocal and claim and family>=.35 and
                          path.route['kind'] in ('recognised','supplied'))
            links.append(dict(group=i,side='onset' if j==0 else 'release',sample=s+offset,
                occurrenceIds=q['occurrenceIds'], transition=i if j==0 else i+1,
                withinWord=bool(support), directionAgreement=agreement,boundarySupport=q[conf],
                timedEvidence=bool(timelocal), uncontested=claim,familySupport=family,accepted=accepted))
    return links
