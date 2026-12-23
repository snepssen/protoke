"""Conservative centre supervision. Unknown or compound strings never become negatives."""
from collections import defaultdict, Counter
from pathlib import Path
import pickle,resource,sys,time
import numpy as np
from sklearn.ensemble import ExtraTreesClassifier
from scipy.ndimage import uniform_filter1d
from sound_inputs import save,read
from sound_learn import anchor,interval
from states import load_rows,shift
from evaluate import conf_report
from continuity import context

FAMILIES=('breath','closure','nasal','noise','vowel')


def bank(r):
    x=r['x']
    envelope=np.c_[x[:,40:60]-x[:,30:31],r['features'][:,20:37],x[:,-4]]
    harmonic=context(x)[:,30:40]
    fast=np.c_[x[:,:6],x[:,6:10]-x[:,0:1],x[:,31:36]]
    z=uniform_filter1d(np.c_[fast,envelope],9,axis=0)
    contrast=np.c_[z-shift(z,-16),shift(z,16)-z]
    return dict(short=fast,envelope=envelope,harmonic=harmonic,contrast=contrast,
                combined=np.c_[fast,envelope,harmonic,contrast])


def centre(r,a,b):
    return np.clip(r['t'].searchsorted(np.linspace(a,b,6)[1:-1]),0,len(r['t'])-1)


def pool(r,features,a,b):
    i,j=r['t'].searchsorted([a,b])
    def stats(x):
        z=x[i:max(i+1,j)]
        return np.r_[z.mean(0),z.std(0)]
    return {k:stats(x) for k,x in features.items()}


def forest():
    return ExtraTreesClassifier(n_estimators=160,min_samples_leaf=2,class_weight='balanced',
                                random_state=1319,n_jobs=1)


def exemplars(rows):
    for k,r in rows.items():
        f=bank(r)
        for e in r['events']:
            name=anchor(e['label'])
            if name=='open' or e['uncertain']:
                continue
            a,b=e['start'],e['end']
            yield dict(k=k,id=e['id'],label=name,song=r['song'],
                       x=dict(E13=interval(r,a,b),**pool(r,f,a,b)),
                       centres=f['combined'][centre(r,a,b)])


def detector(train):
    # Independent scores allow combinations. There is no frame-level truth for mixtures.
    y=np.repeat([s['label'] for s in train],4)
    x=np.vstack([s['centres'] for s in train])
    return [ExtraTreesClassifier(n_estimators=48,min_samples_leaf=4,random_state=1616,
                                n_jobs=1).fit(x,y==name) for name in FAMILIES]


def activate(models,r):
    x=bank(r)['combined']
    return np.column_stack([m.predict_proba(x)[:,1] for m in models]).astype('f')


def choose(v,threshold=.55):
    return FAMILIES[np.argmax(v)] if max(v)>=threshold else 'unknown'


def describe(pairs):
    info=conf_report(pairs)
    info['missing']=sum(y=='missing' for x,y in pairs)
    info['coverage']=1-(info['missing']+info['unknown'])/len(pairs)
    return info


def tracks(out,k,r,models):
    with np.load(out/f'{k}.npz') as f:
        renewal=f['state']
    scores=activate(models,r)
    x=r['x']
    hz=x[:,-3]*500
    voiced=x[:,-4]
    delta=12*np.log2(shift(hz,12).clip(1)/shift(hz,-12).clip(1))
    ok=(shift(voiced,12)>.5)&(shift(voiced,-12)>.5)&(shift(hz,12)>0)&(shift(hz,-12)>0)
    smooth=uniform_filter1d(scores,9,axis=0)
    change=np.abs(shift(smooth,12)-shift(smooth,-12)).max(1)
    discrete=np.where(scores.max(1)>=.55,scores.argmax(1),-1)
    np.savez_compressed(out/'attributes'/f'{k}.npz',samples=r['t'],families=FAMILIES,
        scores=scores,discrete=discrete,voicing=voiced,hz=hz,semitones=np.where(ok,delta,np.nan),
        decayDb=shift(x[:,30],-8)-shift(x[:,30],8),burst=x[:,2],flatness=x[:,1],
        familyChange=change,renewal=renewal)
    return scores


def main(out):
    rows=load_rows()
    paths=read(out/'paths.json')
    links=read(out/'links.json')
    for tag,v in read(out/'rank.json').items():
        paths[tag],links[tag]=v['paths'],v['links']
    samples=list(exemplars(rows))
    results,joint=defaultdict(list),defaultdict(list)
    costs={}
    observations={}
    audit=[]
    (out/'attributes').mkdir()
    pred=read(out/'predictions.json')
    for song in sorted({r['song'] for r in rows.values()}):
        train=[s for s in samples if s['song']!=song]
        test=[s for s in samples if s['song']==song]
        y=[s['label'] for s in train]
        tick=time.perf_counter()
        models=detector(train)
        trained=time.perf_counter()-tick
        for key in train[0]['x']:
            m=forest().fit([s['x'][key] for s in train],y)
            output=m.predict([s['x'][key] for s in test])
            results[key].extend(zip([s['label'] for s in test],output))
            if key=='E13':
                baseline=m
        nodes=sum(t.tree_.node_count for m in models for t in m.estimators_)
        costs[song]=dict(train=trained,bytes=len(pickle.dumps(models)),nodes=nodes,
                         examples=Counter(y),inference=0.)
        for k,r in rows.items():
            if r['song']!=song:
                continue
            tick=time.perf_counter()
            scores=tracks(out,k,r,models)
            costs[song]['inference']+=time.perf_counter()-tick
            def summary(a,b):
                return scores[centre(r,a,b)].mean(0)
            for e in r['events']:
                label=anchor(e['label'])
                if label=='open' or e['uncertain']:
                    continue
                v=summary(e['start'],e['end'])
                results['continuous'].append((label,choose(v,0)))
                results['selective'].append((label,choose(v)))
                audit.append(dict(clip=k,id=e['id'],reference=label,predicted=choose(v,0),
                                  probabilities=dict(zip(FAMILIES,v))))
            spans=sorted({tuple(p) for stream in paths.values() for p in stream[k]})
            spec=dict(zip(spans,baseline.predict([interval(r,*p) for p in spans]))) if spans else {}
            for tag,path in paths.items():
                for e in r['eligible']:
                    label=anchor(e['label'])
                    if label=='open':
                        continue
                    idx=links[tag][k].get(str(e['id']))
                    guesses=['missing']*3
                    if idx is not None:
                        p=tuple(path[k][idx])
                        v=summary(*p)
                        guesses=[spec[p],choose(v,0),choose(v)]
                    for name,g in zip(('E13','continuous','selective'),guesses):
                        joint[tag,name].append((label,g))
            complete=[]
            for i,(a,b) in enumerate(paths['state'][k]):
                v=summary(a,b)
                complete.append(dict(id=i+1,start=a,end=b,status='candidate',
                    sound=dict(coarse=choose(v),probability=dict(zip(FAMILIES,v)),
                               literal='',strength=0)))
            starts,ends=pred[k]['state']['edges']
            unresolved=([dict(start=None,end=ends[0]),dict(start=starts[-1],end=None)]
                        if starts else [dict(start=None,end=None)])
            observations[k]=dict(rate=r['sr'],masterOffset=r['offset'],lane=r['lane'],frames=r['frames'],
                recording=song,units=complete,open=unresolved,alternativePaths='paths.json',
                continuous=f'attributes/{k}.npz',evidence=f'{k}.npz')
    report=dict(conditional={k:describe(v) for k,v in results.items()},
        joint={k:{m:describe(joint[k,m]) for m in ('E13','continuous','selective')} for k in paths})
    save(out/'occurrences.json',observations)
    save(out/'recognition.json',report)
    save(out/'cues.json',audit)
    save(out/'attribute-cost.json',dict(folds=costs,rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    assert report['conditional']['E13']['correct']==145 and report['joint']['E13']['E13']['correct']==42


if __name__=='__main__':
    main(Path(sys.argv[1]))
