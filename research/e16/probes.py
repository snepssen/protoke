"""Secondary representation probes. No reuse of primary holdout scores for calibration."""
from pathlib import Path
import sys
import numpy as np
from scipy.linalg import eigh
from scipy.ndimage import gaussian_filter1d,maximum_filter1d
from sklearn.discriminant_analysis import LinearDiscriminantAnalysis
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
from states import load_rows,shift,cuts,decode
from attributes import detector,activate,exemplars,describe
from sound_inputs import W,read,save
from sound_score import assign
from benchmark import stats,boundaries


def slow(train):
    # Minimise 20 ms displacement at fixed variance, using no labels or cross-clip pairs.
    z=[r['features'].astype(float) for r in train]
    x=np.vstack(z)
    mu,sd=x.mean(0),x.std(0).clip(.01)
    dx=np.vstack([v[8:]-v[:-8] for v in z])/sd
    covariance=np.cov(((x-mu)/sd).T)
    _,vec=eigh(np.cov(dx.T),covariance+.01*np.eye(len(mu)))
    return mu,sd,vec[:,:10]


def traces(r,sfa,det):
    mu,sd,basis=sfa
    z=((r['features']-mu)/sd)@basis
    p=activate(det,r)
    q=np.eye(6)[np.where(p.max(1)>=.55,p.argmax(1),5)]
    gate=np.clip((maximum_filter1d(r['x'][:,0],17)+62)/30,0,1)
    def score(y):
        a=gaussian_filter1d(y,4,axis=0)
        return gate*(1-np.exp(-np.linalg.norm(shift(a,8)-shift(a,-8),axis=1)))
    return dict(slow=score(z/np.sqrt(z.shape[1])),discrete=score(q),attributes=score(p))


def main(out):
    rows=load_rows()
    old=read(W/'acoustic.json')
    for k,r in rows.items():
        r['novelty']=old[k]['edges']['spectral'][0]
    songs=sorted({r['song'] for r in rows.values()})
    samples=list(exemplars(rows))
    results={}
    config={}
    rare={key:[] for key in ('envelope','contrast','combined','E13')}
    for i,held in enumerate(songs):
        training=set(songs)-{held}
        val=songs[(i+1)%7]
        def compute(train,target):
            sfa=slow([r for r in rows.values() if r['song'] in train])
            det=detector([s for s in samples if s['song'] in train])
            return {k:traces(r,sfa,det) for k,r in rows.items() if r['song']==target}
        dev=compute(training-{val},val)
        test=compute(training,held)
        config[held]={}
        for tag in ('slow','attributes','discrete'):
            def path(k,s,spacing,threshold):
                r=rows[k]
                ids=cuts(r,s[tag],spacing)
                return decode(r,s[tag],ids[s[tag][ids]>=threshold])
            def quality(choice):
                hits=n=total=0
                for k,s in dev.items():
                    p=path(k,s,*choice)['pairs']
                    hits+=len(assign(p,rows[k]['reference'],.03*rows[k]['sr']))
                    n+=len(p)
                    total+=len(rows[k]['reference'])
                return 2*hits/(n+total),-n
            setting=max(((d,t) for d in (42,68,95) for t in (.08,.16,.24,.32,.4,.48,.56,.64)),key=quality)
            config[held][tag]=setting
            for k,s in test.items():
                results.setdefault(k,{})[tag]=path(k,s,*setting)
        train=[s for s in samples if s['song'] in training]
        test_samples=[s for s in samples if s['song']==held]
        for name in rare:
            model=make_pipeline(StandardScaler(),LinearDiscriminantAnalysis(
                solver='lsqr',shrinkage='auto',priors=np.ones(5)/5))
            model.fit([e['x'][name] for e in train],[e['label'] for e in train])
            pred=model.predict([e['x'][name] for e in test_samples])
            rare[name].extend(zip([e['label'] for e in test_samples],pred))
    summary={}
    for tag in results['T01']:
        score,_=stats(rows,{k:r[tag]['pairs'] for k,r in results.items()})
        summary[tag]=dict(interval=score,boundary=boundaries(rows,results,tag))
    save(out/'probes.json',dict(settings=config,streams=results,results=summary,
                                 balanced={k:describe(v) for k,v in rare.items()}))


if __name__=='__main__':
    main(Path(sys.argv[1]))
