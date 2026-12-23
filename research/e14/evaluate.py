"""Score interval identity, endpoints and continuity without changing predictions."""
from collections import Counter, defaultdict
from statistics import median
import numpy as np
from scipy.optimize import milp, Bounds, LinearConstraint
from scipy.sparse import lil_matrix
from sound_inputs import W, read, save
from sound_learn import anchor
from sound_score import assign, valid, edges, summarize

BRANCHES=('greedy','local','joint','release','recover')


def coordinates(u):
    return u['start'],u['end']


def reference_bound(spans, alternatives, rate):
    """Integer program for the strongest diagnostic with unique distinct endpoints."""
    tol=.03*rate
    matches=[(i,a,b) for i,(l,r) in enumerate(spans) for a,b in alternatives
             if abs(a-l)<=tol and abs(b-r)<=tol]
    if not matches:
        return 0
    indices={}
    for triple in matches:
        for j,k in enumerate(triple):
            key=j,k
            indices.setdefault(key,len(indices))
    matrix=lil_matrix((len(indices),len(matches)),dtype=float)
    for col,triple in enumerate(matches):
        for j,k in enumerate(triple):
            matrix[indices[j,k],col]=1
    result=milp(-np.ones(len(matches)),integrality=np.ones(len(matches)),
                bounds=Bounds(0,1),constraints=LinearConstraint(matrix.tocsc(),0,1))
    if not result.success:
        raise RuntimeError(result.message)
    return int(round(-result.fun))


def coverage(a,b):
    return max(0,min(a[1],b[1])-max(a[0],b[0]))/(b[1]-b[0])


def covers_two(proposal,refs,split=False):
    support=[r for r in refs if coverage(proposal,r)>=.60 and
             (not split or coverage(r,proposal)>=.20)]
    return any(a[1]<=b[0] or b[1]<=a[0] for i,a in enumerate(support) for b in support[i+1:])


def overlaps(spans):
    return [(i,j) for i,a in enumerate(spans) for j,b in enumerate(spans)
            if i<j and max(a[0],b[0])<min(a[1],b[1])]


def conf_report(rows):
    classes=('breath','closure','nasal','noise','vowel','unknown','missing')
    table={k:{p:0 for p in classes} for k in classes}
    for ref,actual in rows:
        table[ref][actual]+=1
    def quotient(a,b):
        return a/b if b else None
    return dict(matrix=table,correct=sum(table[k][k] for k in classes[:5]),n=len(rows),
                classScores={k:dict(hit=table[k][k],reference=sum(table[k].values()),
                      recall=quotient(table[k][k],sum(table[k].values())),
                      precision=quotient(table[k][k],sum(v[k] for v in table.values())))
                      for k in classes[:5]},unknown=sum(v['unknown'] for v in table.values()))


def interval_score(variants,ref,cached):
    branches=tuple(next(iter(variants.values()))['branches'])
    totals={k:Counter() for k in branches}
    per_song=defaultdict(lambda:{k:Counter() for k in branches})
    condition={k:[] for k in branches}
    segmented={k:[] for k in branches}
    audit,case={},{}
    for name,row in variants.items():
        sr=row['rate']
        rt=ref[name]
        eligible=[e for e in rt['events'] if valid(e,sr,'start') and valid(e,sr,'end')]
        spans=list(map(coordinates,eligible))
        repeat_ids={e['id'] for prev,e in zip(rt['events'],rt['events'][1:])
                    if prev['label']==e['label'] and valid(e,sr,'start')}
        audit[name]={}
        for tag,branch in row['branches'].items():
            units=branch['units']
            complete=[u for u in units if u['end'] is not None]
            proposals=list(map(coordinates,complete))
            matching=assign(proposals,spans,.03*sr)
            count=Counter(eligible=len(eligible),complete=len(complete),matched=len(matching),
                          openStarts=len(units)-len(complete),openReleases=len(branch['openReleases']),
                          merges=sum(covers_two(p,spans) for p in proposals),
                          splits=sum(covers_two(r,proposals,True) for r in spans),
                          overlapReference=len(overlaps(spans)),overlapProposed=len(overlaps(proposals)))
            count['overlapHit']=sum(i in matching and j in matching and
                 max(proposals[matching[i]][0],proposals[matching[j]][0])<
                 min(proposals[matching[i]][1],proposals[matching[j]][1]) for i,j in overlaps(spans))
            count['repeatComplete']=sum(eligible[i]['id'] in repeat_ids for i in matching)
            count['repeatCompleteRef']=sum(e['id'] in repeat_ids for e in eligible)
            group=[(i,e['start']) for i,e in enumerate(rt['events']) if valid(e,sr,'start')]
            sm=assign([u['start'] for u in units],[s for i,s in group],.03*sr)
            count['repeatStarts']=sum(rt['events'][group[j][0]]['id'] in repeat_ids for j in sm)
            count['repeatRef']=len(repeat_ids)
            count['unknownClass']=sum(u.get('sound',{}).get('accepted')=='unknown' for u in complete)
            if 'allowed' in branch:
                count['referenceBound']=reference_bound(spans,branch['allowed'],sr)
            count['addedOn']=sum(u.get('onSource')=='novelty' for u in complete)
            count['addedOff']=sum(bool(u.get('offSource') and u['offSource']!='learned') for u in complete)
            count['matchedAddedOn']=sum(complete[j].get('onSource')=='novelty' for j in matching.values())
            count['matchedAddedOff']=sum(bool(complete[j].get('offSource') and complete[j]['offSource']!='learned') for j in matching.values())
            for i,e in enumerate(eligible):
                family=anchor(e['label'])
                if family=='open':
                    continue
                sound=complete[matching[i]]['sound'] if i in matching else {}
                condition[tag].append((family,sound.get('coarse','missing')))
                segmented[tag].append((family,sound.get('accepted',sound.get('coarse','missing'))))
            totals[tag].update(count)
            per_song[rt['song']][tag].update(count)
            audit[name][tag]=dict(count, matches={eligible[i]['id']:dict(unit=complete[j]['id'],
                start=complete[j]['start'],end=complete[j]['end']) for i,j in matching.items()})
        case[name]=dict(rate=sr,offset=rt['offset'],track=row['track'],song=rt['song'],reference=rt['events'],
                        methods=audit[name])
    def accuracy(c):
        return dict(c, precision=c['matched']/c['complete'] if c['complete'] else None,
                    recall=c['matched']/c['eligible'] if c['eligible'] else None)
    return dict(totals={k:accuracy(c) for k,c in totals.items()},
                recordings={s:{k:accuracy(c) for k,c in v.items()} for s,v in per_song.items()},
                jointClass={k:conf_report(v) for k,v in condition.items()},
                operationalJointClass={k:conf_report(v) for k,v in segmented.items()}),case


def edge_metrics(variants,ref,cached):
    output={}
    new = [k for k in ('Joint','Release','Recover','Prior','Selective')
           if k.lower() in variants['T01']['branches']]
    for tag in (*cached['T01']['edges'],*('output'+k for k in new)):
        report={}
        for ms in (10,20,30,50,100,'all30'):
            report[ms]={}
            for axis,key in enumerate(('start','end')):
                rows=[]
                for name,r in variants.items():
                    if tag.startswith('output'):
                        branch=r['branches'][tag[6:].lower()]
                        pred=[u[key] for u in branch['units'] if u[key] is not None]
                        if axis==1:
                            pred+=branch['openReleases']
                    else:
                        pred=cached[name]['edges'][tag][axis]
                    rows.append(edges(ref[name]['events'],pred,r['rate'],key,
                                      30 if ms=='all30' else ms,ms=='all30')[0])
                score=summarize(rows)
                err=np.abs([x for row in rows for x in row[3]])
                score.update(p90=float(np.percentile(err,90)),p95=float(np.percentile(err,95)),
                    strictF1=2*score['hit']/(score['reference']+score['proposals']))
                report[ms][key]=score
        output[tag]=report
    return output


def evaluate(out,refs,variants,cached,conditional):
    scores,audit=interval_score(variants,refs,cached)
    scores['boundaries']=edge_metrics(variants,refs,cached)
    rows=[(anchor(e['label']),p) for k,r in refs.items()
          for e,p in zip(r['events'],conditional[k]) if not e['uncertain'] and anchor(e['label'])!='open']
    scores['conditional']={field:conf_report([(a,b[field]) for a,b in rows])
                           for field in ('baseline','enhanced','coarse','accepted')}
    scores['motion']={k:[dict(id=u['id'],start=u['start'],end=u['end'],
                            motion=u['motion']) for u in variants[k]['branches']['release']['units']]
                       for k in ('T01','T08','T05','T25','T43','T59')}
    save(out/'benchmark.json',scores)
    save(out/'interval-comparison.json',audit)
