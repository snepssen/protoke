"""Re-score all streams against the same sample clocks and one-to-one masks."""
from collections import Counter,defaultdict
import sys
from pathlib import Path
import numpy as np
from states import load_rows,METHODS
from sound_inputs import W,R,read,save,require
from sound_score import assign,edges,summarize,valid
from evaluate import covers_two,overlaps
from sound_learn import link

BUDGET=(50,75,100,125,150)


def proposals(rows,out):
    old=read(W/'acoustic.json')
    latest=read(R/'runs/e15/candidate-layer.json')
    strict=read(R/'runs/e15/acoustic-layer-strict.json')['clips']
    new=read(out/'predictions.json')
    streams={}
    for k,row in rows.items():
        def legacy(tag):
            grid=old[k]['edges'][tag]
            return dict(edges=grid,pairs=[[e['start'],e['end']] for e in link(grid,row['sr']) if e['end'] is not None])
        def original(branch):
            pairs=[[u['start'],u['end']] for u in latest[k]['branches'][branch]]
            starts,ends=old[k]['edges']['learned']
            return dict(edges=[starts,sorted(set(ends)|{b for a,b in pairs})],pairs=pairs)
        fixed=strict[k]
        strict_pairs=[[u['start'],u['end']] for u in fixed['occurrences'] if u['end'] is not None]
        selected=dict(edges=[old[k]['edges']['learned'][0],sorted(
            [b for a,b in strict_pairs]+[u['end'] for u in fixed['openReleases']])],pairs=strict_pairs)
        e14=original('E14original')
        e14['edges']=[sorted(set(originals)|{p[i] for p in e14['pairs']}) for i,originals in enumerate(old[k]['edges']['learned'])]
        streams[k]=dict(E9=legacy('spectral'),E13=legacy('learned'),E14=e14,
                        E15strict=selected,E15add=original('E15append'),**new[k])
        for method in ('state','hybrid'):
            candidate=new[k][method]
            primary=streams[k]['E15add']
            pairs=list(primary['pairs'])
            for a,b in candidate['pairs']:
                if not any(max(abs(a-c),abs(b-d))<=.030*row['sr'] for c,d in pairs):
                    pairs.append([a,b])
            added=[sorted(set(ends)|{p[i] for p in pairs}) for i,ends in enumerate(primary['edges'])]
            streams[k][method+'Add']=dict(edges=added,pairs=pairs)
    return streams


def stats(rows,paths):
    counts=Counter()
    by_song=defaultdict(Counter)
    matches={}
    for k,r in rows.items():
        sr=r['sr']
        ref=r['reference']
        proposals=paths[k]
        linked=assign(proposals,ref,.03*sr)
        matches[k]={r['eligible'][i]['id']:j for i,j in linked.items()}
        c=Counter(ref=len(ref),n=len(proposals),hits=len(linked),
                  merge=sum(covers_two(p,ref) for p in proposals),
                  split=sum(covers_two(q,proposals,True) for q in ref))
        c['overlapTotal']=len(overlaps(ref))
        c['overlapPredicted']=len(overlaps(proposals))
        for i,j in overlaps(ref):
            if i in linked and j in linked:
                a,b=proposals[linked[i]],proposals[linked[j]]
                c['overlapHit']+=int(max(a[0],b[0])<min(a[1],b[1]))
        for i,(l,h) in enumerate(ref):
            t=r['t']
            level=r['x'][:,0]
            m=(t>=l)&(t<min(h,l+.020*sr))
            context=((t>=l-.040*sr)&(t<l))|((t>=h)&(t<h+.040*sr))
            if m.any() and context.any() and np.mean(level[m])<np.mean(level[context])-6:
                c['weak']+=1
                c['weakHit']+=int(i in linked)
            if min([abs(l-a) for a in r['novelty']]+[sr])>.030*sr:
                c['noAttack']+=1
                c['noAttackHit']+=int(i in linked)
            if i and abs(l-ref[i-1][1])<=.003*sr:
                c['contact']+=1
                if i in linked and i-1 in linked:
                    c['contactHit']+=int(abs(proposals[linked[i]][0]-proposals[linked[i-1]][1])<=.003*sr)
        counts.update(c)
        by_song[r['song']].update(c)
    return dict(counts,precision=counts['hits']/max(1,counts['n']),recall=counts['hits']/counts['ref'],
                bySong=by_song),matches


def boundaries(rows,streams,tag):
    report={}
    for ms in (10,20,30,50,100):
        report[ms]={}
        for axis,key in enumerate(('start','end')):
            scores=[]
            repeat=Counter()
            for k,r in rows.items():
                events=r['events']
                pred=streams[k][tag]['edges'][axis]
                rec,links=edges(events,pred,r['sr'],key,ms)
                scores.append(rec)
                if axis==0:
                    for j,e in enumerate(events):
                        if j and e['label']==events[j-1]['label'] and valid(e,r['sr'],'start'):
                            repeat['n']+=1
                            repeat['hit']+=int(j in links)
            summary=summarize(scores)
            errors=[abs(v) for s in scores for v in s[3]]
            summary.update(p90=float(np.percentile(errors,90)),p95=float(np.percentile(errors,95)),
                           strictF1=2*summary['hit']/(summary['reference']+summary['proposals']),repeat=repeat)
            report[ms][key]=summary
    return report


def main(out):
    rows=load_rows()
    streams=proposals(rows,out)
    benchmarks={}
    links={}
    paths={}
    old=read(W/'acoustic.json')
    for k,r in rows.items():
        r['novelty']=old[k]['edges']['spectral'][0]
    for tag in streams['T01']:
        paths[tag]={k:stream[tag]['pairs'] for k,stream in streams.items()}
        interval,links[tag]=stats(rows,paths[tag])
        open_counts=[sum(len(s[tag]['edges'][i])-len(s[tag]['pairs']) for s in streams.values())
                     for i in (0,1)]
        benchmarks[tag]=dict(interval=interval,boundary=boundaries(rows,streams,tag),
                             openCounts=open_counts if not tag.endswith('Add') else None)
        if tag in METHODS:
            budget={}
            for pct in BUDGET:
                spans={k:s[tag]['budgets'][str(pct)] for k,s in streams.items()}
                budget[pct],mapping=stats(rows,spans)
                if pct==100:
                    assert all(len(spans[k])==rows[k]['quota'] for k in rows)
                    paths[tag+'323']=spans
                    links[tag+'323']=mapping
            benchmarks[tag]['budget']=budget
            ceiling=0
            for k,r in rows.items():
                pool=[p for seq in streams[k][tag]['budgets'].values() for p in seq]
                unique=sorted(set(map(tuple,pool+paths[tag][k])))
                ceiling+=min(r['quota'],len(assign(unique,r['reference'],.03*r['sr'])))
            benchmarks[tag]['referenceAssisted']=ceiling
    for tag,expected in [('E9',138),('E13',149),('E14',156),('E15strict',153),('E15add',161)]:
        require(benchmarks[tag]['interval']['hits']==expected,tag)
    retention={}
    for tag,data in links.items():
        retention[tag]={}
        for base in ('E13','E15strict','E15add'):
            a={(k,i) for k,v in links[base].items() for i in v}
            b={(k,i) for k,v in data.items() for i in v}
            retention[tag][base]=dict(preserved=len(a&b),lost=len(a-b),gained=len(b-a))
    save(out/'benchmark.json',benchmarks)
    save(out/'retention.json',retention)
    save(out/'paths.json',paths)
    save(out/'links.json',links)


if __name__=='__main__':
    main(Path(sys.argv[1]))
