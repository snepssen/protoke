"""Small endpoint rankings. Acoustic timing and linguistic confidence remain distinct."""
from pathlib import Path
import math
import sys
import time
import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from sound_inputs import save
from sound_score import valid
from states import load_rows,shift


def matrix(row,side):
    x,p=row['x'],row['p']
    a=x[:,40:60]-x[:,30:31]
    level=x[:,0]
    before,after=shift(level,-6),shift(level,6)
    return np.c_[p[:,side],p[:,1-side],p[:,4],x[:,1],x[:,2:6],x[:,31:35],
                 after-before, np.minimum(before,after)-level,
                 np.std(shift(a,6)-shift(a,-6),axis=1),
                 x[:,-4],shift(x[:,-4],6)-shift(x[:,-4],-6),
                 np.maximum(before,after)]


def dataset(rows):
    results={}
    for k,row in rows.items():
        t=row['t']
        results[k]=[]
        for side,key in enumerate(('start','end')):
            edges=np.asarray([e[key] for e in row['events'] if valid(e,row['sr'],key)])
            if not len(edges):
                results[k].append((np.empty((0,matrix(row,side).shape[1])),np.empty(0,dtype=bool)))
                continue
            nearest=np.min(abs(t[:,None]-edges[None,:]),axis=1)/row['sr']
            keep=(nearest<=.075)&(t>.025*row['sr'])&(t<2.375*row['sr'])&(np.arange(len(t))%6==0)
            results[k].append((matrix(row,side)[keep],nearest[keep]<=.030))
    return results


def fit(rows,material,train):
    models=[]
    for axis in (0,1):
        pool=[material[k][axis] for k,r in rows.items() if r['song'] in train]
        x=np.concatenate([q[0] for q in pool])
        y=np.concatenate([q[1] for q in pool])
        models.append(make_pipeline(StandardScaler(),LogisticRegression(C=.12,max_iter=400)).fit(x,y))
    return models


def ci(k,n):
    if not n:
        return None
    z=1.96
    p=k/n
    scale=1+z*z/n
    mid=(p+z*z/(2*n))/scale
    half=z*math.sqrt(p*(1-p)/n+z*z/(4*n*n))/scale
    return [max(0,mid-half),min(1,mid+half)]


def bins(scores,truth):
    results=[]
    for lo,hi in zip((0,.20,.40,.60,.80),(.20,.40,.60,.80,1.00001)):
        window=(scores>=lo)&(scores<hi)
        n=int(window.sum())
        k=int(truth[window].sum())
        results.append(dict(range=[lo,min(1,hi)],n=n,correct=k,observed=k/n if n else None,
                            meanScore=float(scores[window].mean()) if n else None,interval=ci(k,n)))
    return results


def risk(scores,truth,denominator=None,extra=()):
    if not len(scores):
        return []
    order=np.argsort(-np.array(scores),kind='stable')
    truth=np.array(truth)[order]
    k=len(truth)
    sizes=set(max(1,round(k*f)) for f in (.2,.4,.6,.8,1.))|{i for i in extra if 0<i<=k}
    return [dict(predicted=n,correct=int(truth[:n].sum()),precision=float(truth[:n].mean()),
            recall=int(truth[:n].sum())/(denominator or k),
            interval=ci(int(truth[:n].sum()),n)) for n in sorted(sizes)]


def portable(models):
    return [dict(mean=m[0].mean_,scale=m[0].scale_,weights=m[1].coef_[0],offset=m[1].intercept_[0])
            for m in models]


def replay(params,row):
    ans=[]
    for axis,model in enumerate(params):
        values=(matrix(row,axis)-model['mean'])/model['scale']
        z=values@model['weights']+model['offset']
        ans.append(1/(1+np.exp(-z.clip(-60,60))))
    return np.column_stack(ans)


def main(out):
    start=time.perf_counter()
    rows=load_rows()
    material=dataset(rows)
    songs=sorted({r['song'] for r in rows.values()})
    results=[dict(learned=[],direct=[],truth=[]) for _ in range(2)]
    for s in songs:
        models=fit(rows,material,[k for k in songs if k!=s])
        for k,r in rows.items():
            if r['song']!=s:
                continue
            for i,(x,y) in enumerate(material[k]):
                if not len(x):
                    continue
                q=results[i]
                q['learned'].extend(models[i].predict_proba(x)[:,1])
                q['direct'].extend(x[:,0])
                q['truth'].extend(y)
    report={}
    for key,d in zip(('onset','release'),results):
        truth=np.array(d['truth'])
        report[key]={m:dict(bins=bins(np.array(d[m]),truth),
                     risk=risk(d[m],truth,int(truth.sum())),
                     brier=float(np.mean((np.array(d[m])-truth)**2)))
                     for m in ('learned','direct')}
        report[key]['n']=len(truth)
        report[key]['positive']=int(truth.sum())
    params=portable(fit(rows,material,songs))
    save(out/'rank-model.json',params)
    save(out/'confidence.json',dict(acousticBoundaryCrossfit=report,
         qualification='One recording excluded per fold. Truth is a reviewed 30 ms nearby boundary '
                      'within ±75 ms sampling support. These are not unconditional event or ownership probabilities.'))
    save(out/'confidence-cost.json',dict(seconds=time.perf_counter()-start))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
