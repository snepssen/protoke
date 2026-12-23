"""One-to-one timing, acoustic identity and reconstruction remain separate endpoints."""
from collections import Counter, defaultdict
from statistics import median
import numpy as np
from scipy.optimize import linear_sum_assignment
from sound_inputs import W, ORIGINAL, read, save


def assign(pred, ref, tol):
    if not len(pred) or not len(ref):
        return {}
    cost = np.max(np.abs(np.array(pred).reshape(len(pred),1,-1)-
                         np.array(ref).reshape(1,len(ref),-1)),axis=2)
    i,j = linear_sum_assignment(np.where(cost<=tol,cost,(max(cost.shape)+1)*(tol+1)))
    return {int(b):int(a) for a,b in zip(i,j) if cost[a,b]<=tol}


def valid(e, sr, k):
    return not e['uncertain'] and .025*sr<e[k]<2.375*sr


def edges(events, pred, sr, key, ms, all_edges=False):
    ref = [(i,e[key]) for i,e in enumerate(events) if all_edges or valid(e,sr,key)]
    matches = assign(pred,[p for i,p in ref],ms*sr/1000)
    linked = {ref[j][0]:i for j,i in matches.items()}
    unknown = sum(i not in linked.values() and not any(
        (all_edges or not e['uncertain']) and e['start']<=p<e['end'] for e in events)
                  for i,p in enumerate(pred))
    errors = [(pred[i]-events[j][key])*1000/sr for j,i in linked.items()]
    return (len(ref),len(pred),unknown,errors),linked


def summarize(rows):
    n,m,u = [sum(r[i] for r in rows) for i in range(3)]
    err = np.array([a for r in rows for a in r[3]])
    h = len(err)
    return dict(reference=n, proposals=m, unknown=u, hit=h, missed=n-h,
                precision=h/(m-u) if m>u else None, recall=h/n if n else None,
                f1=2*h/(n+m-u) if n+m-u else None,
                medianAbsMs=float(np.median(abs(err))) if h else None,
                signedMs=float(np.median(err)) if h else None)


def evaluate(ref, acoustic, oracle):
    result, folds, repeats, motion, audit = {}, {}, [], [], {}
    methods = list(acoustic['T01']['edges'])
    for method in methods:
        result[method]={}
        for ms,all_edges in [(10,False),(30,False),(50,False),(100,False),(30,True)]:
            tag = 'all30' if all_edges else str(ms)
            result[method][tag]={}
            for axis,key in enumerate(('start','end')):
                grouped = defaultdict(list)
                for name,row in ref.items():
                    r = acoustic[name]
                    events = row['events']
                    score,links = edges(events,r['edges'][method][axis],r['sr'],key,ms,all_edges)
                    grouped[row['song']].append(score)
                    if tag=='30':
                        audit.setdefault(name,{}).setdefault(method,{})[key]=[
                            dict(event=events[j]['id'],sample=r['edges'][method][axis][i]) for j,i in links.items()]
                        if axis==0:
                            for j,e in enumerate(events):
                                if j and e['label']==events[j-1]['label'] and valid(e,r['sr'],key):
                                    repeats.append(dict(method=method,clip=name,id=e['id'],hit=j in links,
                                                        both=j in links and j-1 in links))
                                    if method=='learned':
                                        motion.append(dict(clip=name,hit=j in links,
                                            predicted=r['units'][links[j]]['motion']['kind'] if j in links else None,
                                            **oracle[name][j]['motion']))
                result[method][tag][key]=summarize([s for g in grouped.values() for s in g])
                if tag=='30':
                    for song,scores in grouped.items():
                        folds.setdefault(song,{}).setdefault(method,{})[key]=summarize(scores)
    save(W/'matches.json',audit)
    save(W/'repeats.json',repeats)
    return dict(boundaries=result,folds=folds,motion=motion,
                repeatStarts={m:Counter('hit' if a['hit'] else 'miss' for a in repeats if a['method']==m)
                              for m in methods})


def identity(ref, acoustic, oracle):
    data = []
    counts = Counter()
    transfer = {}
    for name,row in ref.items():
        events = row['events']
        r = acoustic[name]
        units = [u for u in r['units'] if u['end'] is not None]
        eligible = [i for i,e in enumerate(events) if valid(e,r['sr'],'start') and valid(e,r['sr'],'end')]
        def span(e):
            return e['start'],e['end']
        links = assign([span(u) for u in units],[span(events[i]) for i in eligible],.03*r['sr'])
        match = {eligible[j]:units[i] for j,i in links.items()}
        transfer[name] = {events[i]['id']:u['id'] for i,u in match.items()}
        counts.update(eligible=len(eligible),complete=len(units),starts=len(r['units']),matched=len(match))
        for i,(e,s) in enumerate(zip(events,oracle[name])):
            if e['uncertain']:
                continue
            data.append(dict(name=name,anchor=s['anchor'],seen=s['seen'],literal=s['literal']==e['label'],
                             coarse=s['coarse'],duration=s['duration'],eligible=i in eligible,
                             recovered=match[i]['sound']['coarse'] if i in match else None))
    save(W/'span-links.json',transfer)
    known = [s for s in data if s['anchor']!='open']
    def score(sub):
        return dict(n=len(sub), duration=sum(a['duration']==a['anchor'] for a in sub),
                    spectral=sum(a['coarse']==a['anchor'] for a in sub),
                    eligible=sum(a['eligible'] for a in sub), linked=sum(bool(a['recovered']) for a in sub),
                    recovered=sum(a['recovered']==a['anchor'] for a in sub),
                    confusion=Counter(a['coarse'] for a in sub))
    return dict(literal=dict(n=len(data),seen=sum(a['seen'] for a in data),hit=sum(a['literal'] for a in data)),
                anchors=score(known), spans=counts, byClass={
                    k:score([a for a in known if a['anchor']==k]) for k in sorted({s['anchor'] for s in known})},
                bySong={song:score([a for a in known if ref[a['name']]['song']==song])
                        for song in sorted({r['song'] for r in ref.values()})})


def controls():
    out = Counter()
    sustain = {}
    for a in read(W/'controls.json'):
        if a['group']=='sustain':
            sustain[a['name']]=Counter(m['kind'] for m in a['motion'])
            continue
        links = assign(a['attacks'],[e[0] for e in a['events']],.030*a['sr'])
        for j,e in enumerate(a['events']):
            if e[2]=='repeat':
                out['reference']+=1
                if j in links:
                    out['hit']+=1
                    out[a['motion'][links[j]]['kind']]+=1
    return dict(digital=out,sustains=sustain)


def lcs(a,b):
    v = [0]*(len(b)+1)
    for x in a:
        row = [0]
        for j,y in enumerate(b):
            row.append(v[j]+1 if x==y else max(row[-1],v[j+1]))
        v = row
    return v[-1]


def language(ref):
    lang = read(W/'language.json')
    result = {}
    for k in ('word','contextual','reconstruction'):
        bySong = defaultdict(Counter)
        detail = {}
        for name,text in read(W/'phrases.json').items():
            tokens = [w[k] for w in lang[name]['words']]
            a = text.split()
            h = lcs(a,tokens)
            detail[name]=dict(reference=len(a),output=len(tokens),ordered=h,unmatched=len(tokens)-h,
                              whole=int(any(tokens[i:i+len(a)]==a for i in range(len(tokens)))))
            bySong[ref[name]['song']].update(detail[name])
        result[k]=dict(totals=sum(bySong.values(),Counter()),bySong=bySong,byClip=detail)
    result['evidence']=dict(clips=len(lang), noWords=[k for k,v in lang.items() if not v['words']],
       possibleSkips=sum(len(x['possibleSkips']) for x in lang.values()),
       states=Counter(w['status'] for x in lang.values() for w in x['words']),
       changes=sum(w['word']!=w['reconstruction'] for x in lang.values() for w in x['words']))
    return result


def main():
    ref = {r['clip']:r for r in read(ORIGINAL/'master.json')}
    acoustic,oracle = read(W/'acoustic.json'),read(W/'oracle.json')
    report = evaluate(ref,acoustic,oracle)
    report.update(identity=identity(ref,acoustic,oracle),controls=controls(),language=language(ref))
    save(W/'scores.json',report)


if __name__=='__main__':
    main()
