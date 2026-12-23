"""One warmed, isolated vocal lane. No E9 detector, stem separator or text model."""
from pathlib import Path
import sys,time,resource
import numpy as np
from sound_inputs import R,save
from attributes import detector,exemplars,activate
from states import fit,infer,load_rows,make_row,cuts
from features import measure


def main(path):
    rows=load_rows()
    model=fit(list(rows.values()),False)
    classifiers=detector(list(exemplars(rows)))
    records={}
    for k in ('lab','slow','yodel','firework','eeps','repeats','objections','chant'):
        with np.load(R/f'runs/e10/{k}.npz') as f:
            y=f['y'].astype('f')
        a=time.perf_counter()
        t,x,_=measure(y,48000)
        b=time.perf_counter()
        r=make_row(dict(x=x,t=t,sr=48000,frames=len(y)))
        _,s=infer(r,model,False)
        ids=cuts(r,s,68)
        _=t[ids[s[ids]>=.32]]
        c=time.perf_counter()
        activate(classifiers,r)
        d=time.perf_counter()
        if k!='lab':
            records[k]=dict(seconds=len(y)/48000,analysis=b-a,coherence=c-b,attributes=d-c)
    save(path,dict(passages=records,rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
        estimate240={key:240*sum(v[key] for v in records.values())/sum(v['seconds'] for v in records.values())
                     for key in ('analysis','coherence','attributes')}))


if __name__=='__main__':
    main(Path(sys.argv[1]))
