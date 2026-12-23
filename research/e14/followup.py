"""Measure a conservative fallback to established E13 pairing."""
import resource
import sys
import time
from pathlib import Path
import numpy as np
from scipy.signal import find_peaks
from sound_inputs import W, ORIGINAL, read, save
from sound_learn import link
from acoustic import Clip, allowed, predict_pairs, optimize, train_pairs, train_class, classify
from evaluate import interval_score, edge_metrics
from lexical import evaluate_language


def support(clip, scores, on, off, model, prior, grid, extra):
    sr=clip.rate
    starts = set(on)
    releases = set(off)
    if not extra:
        return starts,releases
    initial = optimize(on,off,scores,{k:0 for k in scores})
    for i,a in enumerate(on):
        nxt=on[i+1] if i+1<len(on) else None
        base=prior.get(a)
        if base is not None and scores.get((a,base),0)>=.41:
            continue
        options=[b for b in grid['spectral'][1] if a+.016*sr<=b<=min(a+.65*sr,(nxt or a+.65*sr)+.06*sr)]
        if nxt is not None:
            v=clip.data
            measure=v['a'][:,1]+.045*v['s'][:,1]+.22*v['p'][:,1]
            peaks, _=find_peaks(measure,distance=max(1,.01*sr/clip.hop))
            options.extend(int(v['t'][p]) for p in peaks if measure[p]>.23 and
                           a+.016*sr<=v['t'][p] and abs(v['t'][p]-nxt)<=.050*sr)
        options=[b for b in sorted(set(options)) if all(abs(b-q)>.012*sr for q in off)]
        values=predict_pairs(clip,model,on,off,[(a,b) for b in options])
        floor=.30 if base is not None else .22
        for (a,b),value in sorted(values.items(), key=lambda item:-item[1])[:2]:
            if value<floor:
                continue
            # A nearby attack is evidence for a search window only.
            bonus=.08*max(0,1-abs(b-nxt)/(.05*sr)) if nxt is not None else 0
            scores[a,b]=float(value+bonus-(.02 if base is not None else .03))
            releases.add(b)
    for b in off:
        if b in initial.values():
            continue
        options=[a for a in grid['spectral'][0] if b-.38*sr<=a<=b-.020*sr and
                 all(abs(a-q)>.019*sr for q in on)]
        values=predict_pairs(clip,model,on,off,[(a,b) for a in options])
        if values:
            (a,b),value=max(values.items(),key=lambda item:item[1])
            if value>=.45:
                scores[a,b]=float(value-.08)
                starts.add(a)
    return starts,releases


def branch(clip,model,grid,extra,name='control',classifier=None):
    on,off=grid['learned']
    prior={u['start']:u['end'] for u in link(grid['learned'],clip.rate) if u['end'] is not None}
    options=set(allowed(on,off,clip.rate))|set(prior.items())
    pairs=sorted(options)
    raw=predict_pairs(clip,model,on,off,pairs)
    scores={p:float(s+(.16 if prior.get(p[0])==p[1] else -.02)) for p,s in raw.items()}
    new_on,new_off=support(clip,scores,on,off,model,prior,grid,extra)
    selected=optimize(sorted(new_on),sorted(new_off),scores,{k:0 for k in scores})
    units=[]
    for a in sorted(set(on)|set(selected)):
        end=selected.get(a)
        units.append(dict(id=f'{name}.{a}',start=a,end=end,identity='unassigned',
            extended=end is not None and end-a>=.35*clip.rate,
            onSource='learned' if a in on else 'novelty',
            offSource=None if end is None else 'learned' if end in off else 'novelty-or-local-release',
            motion=clip.attributes(a),
            alternatives=[dict(end=b,score=s,selected=b==end,source='learned' if b in off else 'secondary')
                          for (q,b),s in sorted(scores.items(),key=lambda item:-item[1]) if q==a]))
    complete=[u for u in units if u['end'] is not None]
    if complete and classifier is not None:
        sounds=classify(clip,[(u['start'],u['end']) for u in complete],classifier)
        for u,s in zip(complete,sounds,strict=True):
            s['enhancedMixture']=s['coarse']
            s['coarse']=s['baseline']
            # The protected mixture lost to the conditional E13 baseline,
            # so use the established family posterior for the follow-up.
            base=classifier[0]
            probs=base.predict_proba([clip.family(u['start'],u['end'],False)])[0]
            s['probability']=dict(zip(base.classes_,probs))
            s['accepted']=s['baseline'] if max(probs)>=.53 else 'unknown'
            u['sound']=s
    return dict(units=units,openReleases=sorted(set(off)-set(selected.values())),allowed=list(scores),
                provisionalStarts={a:[dict(end=b,score=s) for (q,b),s in scores.items() if q==a]
                                   for a in sorted(new_on-set(on)-set(selected))})


def run(out):
    started=time.perf_counter()
    refs={r['clip']:r for r in read(ORIGINAL/'master.json')}
    cached=read(W/'acoustic.json')
    paths={k:Clip(W/(k+'.npz')) for k in refs}
    for song in sorted({r['song'] for r in refs.values()}):
        training=[(paths[k],cached[k]['edges'],r['events']) for k,r in refs.items() if r['song']!=song]
        model=train_pairs(training)
        classifier=train_class(training)
        for k,r in refs.items():
            if r['song']!=song:
                continue
            for tag,extra in (('prior',False),('selective',True)):
                result[k]['branches'][tag]=branch(paths[k],model,cached[k]['edges'],extra,k,classifier)
        print('held out',song,flush=True)
    save(out/'candidate-layer.json',result)
    benchmark,audit=interval_score(result,refs,cached)
    benchmark['boundaries']=edge_metrics(result,refs,cached)
    save(out/'benchmark.json',benchmark)
    save(out/'interval-comparison.json',audit)
    evaluate_language(out,refs,result)
    save(out/'cost.json',dict(seconds=time.perf_counter()-started,
         peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
         fileBytes={f.name:f.stat().st_size for f in out.iterdir()}))


if __name__=='__main__':
    root=Path(sys.argv[1])
    out=root/'followup'
    out.mkdir(mode=0o700)
    result=read(root/'candidate-layer.json')
    run(out)
