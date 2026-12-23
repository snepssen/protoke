"""Measure weak-release recovery with frozen, equal per-clip budgets."""
from collections import Counter, defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from evaluate import coordinates, covers_two, reference_bound
from sound_inputs import W, R, ORIGINAL, read, save, digest, require
from sound_score import assign, valid
from repair import ReleaseClip, model_fit, freeze_pool, apply, surviving, unrestricted_pool

TOLERANCES=(10,20,30,50,100)
PRIMARY=('E13','E14native','E14ranked','E15open','E15guarded','E15ranked')


def match(spans,refs,rate,ms):
    coords=[coordinates(r) for r in refs]
    return assign([coordinates(u) for u in spans],coords,rate*ms/1000)


def distribution(errors):
    if not errors:
        return None
    return dict(zip(('median','p90','p95'),np.percentile(np.abs(errors),[50,90,95])))


def metrics(proposals,events,rate):
    eligible=[e for e in events if valid(e,rate,'start') and valid(e,rate,'end')]
    matched=match(proposals,eligible,rate,30)
    e=[eligible[j] for j in matched]
    error=(np.array([coordinates(proposals[i]) for i in matched.values()]).reshape(-1,2)-
           np.array([coordinates(p) for p in e]).reshape(-1,2))*1000/rate
    base=[coordinates(u) for u in eligible]
    candidates=[coordinates(u) for u in proposals]
    known_hits=match(proposals,events,rate,30)
    return dict(eligible=len(eligible),count=len(proposals),hits=len(matched),
                tolerance={ms:len(match(proposals,eligible,rate,ms)) for ms in TOLERANCES},
                inclusiveHits=len(known_hits),inclusiveReference=len(events),
                startErrors=error[:,0].tolist(),releaseErrors=error[:,1].tolist(),
                merges=sum(covers_two(p,base) for p in candidates),
                splits=sum(covers_two(p,candidates,True) for p in base),
                matched={r['id']:proposals[matched[j]] for j,r in enumerate(eligible) if j in matched},
                unknown=sum(i not in matched.values() and not any(
                   p['start']<u['end'] and u['start']<p['end'] for p in events)
                            for i,u in enumerate(proposals)))


def delta(baseline,other,changes,attacks,rate):
    prev=baseline['matched']
    current=other['matched']
    lost=sorted(set(prev)-set(current))
    gained=sorted(set(current)-set(prev))
    changed={p['current']['start']:p for p in changes}
    donors={p['donor']['start'] for p in changes if p.get('donor')}
    affected=set()
    for i,a in enumerate(attacks):
        if a in changed:
            affected.update(attacks[max(0,i-1):i]+attacks[i+1:i+2])
    reasons=Counter()
    for j in lost:
        a=prev[j]['start']
        reasons['donor' if a in donors else 'moved' if a in changed else 'other']+=1
    old_ends={j:p['end'] for j,p in prev.items()}
    new_ends={j:p['end'] for j,p in current.items()}
    return dict(lost=lost,gained=gained,lossReasons=reasons,
                affectedNeighbours=sum(p['start'] in affected for p in prev.values()),
                lostNeighbours=sum(prev[j]['start'] in affected for j in lost),
                neighbourEndpointChanges=sum(j in new_ends and old!=new_ends[j] and
                    prev[j]['start'] in affected for j,old in old_ends.items()))


def summary(clip_scores,gold):
    totals={}
    for name in next(iter(clip_scores.values()))['methods']:
        rows=[r['methods'][name] for r in clip_scores.values()]
        counts=Counter()
        for row in rows:
            counts.update({k:row[k] for k in ('eligible','count','hits','inclusiveHits','inclusiveReference',
                                          'merges','splits','unknown')})
            counts['gained']+=len(row['delta']['gained'])
            counts['lost']+=len(row['delta']['lost'])
            for k in ('lostNeighbours','affectedNeighbours','neighbourEndpointChanges'):
                counts[k]+=row['delta'][k]
        totals[name]=dict(counts,precision=counts['hits']/counts['count'],
             recall=counts['hits']/counts['eligible'],
             tolerance={ms:sum(row['tolerance'][ms] for row in rows) for ms in TOLERANCES},
             releaseError=distribution([v for row in rows for v in row['releaseErrors']]),
             onsetError=distribution([v for row in rows for v in row['startErrors']]),
             byRecording={song:sum(r['methods'][name]['hits'] for r in clip_scores.values() if r['song']==song)
                          for song in sorted({r['song'] for r in clip_scores.values()})})
    totals['referenceAssistedCeiling']=sum(gold.values())
    return totals


def regressions(clip_scores):
    cases={}
    for name,ids in {'T02':(9,10,11,12),'T24':(5,), 'T43':(4,)}.items():
        row=clip_scores[name]
        cases[name]=dict(rate=row['rate'],quota=row['quota'],
          events=[dict(id=e['id'],label=e['label'],start=e['start'],end=e['end'],
                       matches={m:s['matched'].get(e['id']) for m,s in row['methods'].items()})
                  for e in row['reference'] if e['id'] in ids])
    return cases


def main(out):
    started=time.perf_counter()
    refs={row['clip']:row for row in read(ORIGINAL/'master.json')}
    require(digest(ORIGINAL/'master.json')==read(W/'lock.json')[str(ORIGINAL/'master.json')],
            'reference hash')
    frozen=read(W/'acoustic.json')
    e14=R/'runs/e14'
    previous=read(e14/'followup/candidate-layer.json')
    clips={k:ReleaseClip(W/(k+'.npz')) for k in refs}
    results,layers,gold={}, {},{}
    for song in sorted({r['song'] for r in refs.values()}):
        training=[(clips[k],frozen[k]['edges'],r['events']) for k,r in refs.items() if r['song']!=song]
        require(len(training)==54,'training fold')
        model=model_fit(training)
        for k,r in refs.items():
            if r['song']!=song:
                continue
            clip=clips[k]
            edges=frozen[k]['edges']
            on,off=edges['learned']
            e13,e14_pool,options,reject,conf=freeze_pool(clip,model,on,off,edges['spectral'][1],
                frozen[k]['units'],previous[k]['branches']['selective']['units'])
            quota=len(e13)
            open_only,swap=apply(on,e13,options,edit_existing=False)
            guarded,changes=apply(on,e13,options)
            expanded,adds=apply(on,e13,options,edit_existing=False,keep_budget=False)
            rank=unrestricted_pool(on,e13,options)
            branches={'E13':e13,'E14native':surviving(e14_pool,quota,True),
                      'E14ranked':surviving(e14_pool,quota),'E15open':open_only,
                      'E15guarded':guarded,'E15ranked':surviving(rank,quota),
                      'E14original':e14_pool,'E15append':expanded}
            require(all(len(branches[tag])==quota for tag in PRIMARY),k+' per-clip budget')
            score={tag:metrics(p,r['events'],clip.rate) for tag,p in branches.items()}
            for tag in branches:
                score[tag]['delta']=delta(score['E13'],score[tag],
                    {'E15open':swap,'E15guarded':changes,'E15append':adds}.get(tag,[]),on,clip.rate)
            results[k]=dict(song=song,rate=clip.rate,quota=quota,reference=r['events'],methods=score)
            strong={(u['start'],u['end']) for u in guarded}
            layers[k]=dict(rate=clip.rate,masterOffset=r['offset'],track=frozen[k]['lane'],
                unknown='unknown',attacks=[dict(id=f'{k}.{a}',start=a,masterStart=r['offset']+a,
                    release=next((b for u,b in strong if u==a),None)) for a in on],branches=branches,
                openReleases=sorted(set(off)-{b for a,b in strong}), changes=changes,openOnlyChanges=swap,
                appendChanges=adds,alternatives=options,rejected=reject)
            spans=[coordinates(e) for e in r['events'] if valid(e,clip.rate,'start') and
                   valid(e,clip.rate,'end')]
            gold[k]=min(quota,reference_bound(spans,sorted({coordinates(p) for p in e13}|
                               {coordinates(p) for ps in options.values() for p in ps}),clip.rate))
        print('held out',song,flush=True)
    stats=summary(results,gold)
    require(stats['E13']['count']==323 and stats['E13']['hits']==149 and
            stats['E14original']['count']==363 and stats['E14original']['hits']==156,'baseline reproduction')
    save(out/'benchmark.json',stats)
    save(out/'interval-comparison.json',results)
    save(out/'candidate-layer.json',layers)
    save(out/'regressions.json',regressions(results))
    save(out/'reference-assisted.json',gold)
    save(out/'inputs.json',dict(e13=digest(W/'primary.sha256'),e14=digest(e14/'results.sha256'),
         reference=digest(ORIGINAL/'master.json'),
         sources={p.name:digest(p) for p in Path.cwd().glob('*.py')},
         protocol=digest(Path('PROTOCOL.md'))))
    save(out/'cost.json',dict(seconds=time.perf_counter()-started,
         peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
         fileBytes={f.name:f.stat().st_size for f in out.iterdir()}))


if __name__=='__main__':
    main(Path(sys.argv[1]))
