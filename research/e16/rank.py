"""Secondary test of preserving complete regions when reducing proposal count."""
import sys
from pathlib import Path
import numpy as np
from states import load_rows
from benchmark import stats
from sound_inputs import W,read,save


def rank(row,state,branches,prefer_natural):
    score=state['state']
    coherence=state['coherence']
    natural={tuple(p) for p in branches['pairs']}
    pool=natural|{tuple(p) for v in branches['budgets'].values() for p in v}
    def key(pair):
        i,j=row['t'].searchsorted(pair)
        inner=coherence[i:j,1].mean()
        return (int(prefer_natural and pair in natural),
                float(min(score[i],score[j])+.18*inner),-i,-j)
    return sorted(pool,key=key,reverse=True)


def main(out):
    rows=load_rows()
    old=read(W/'acoustic.json')
    pred=read(out/'predictions.json')
    paths=read(out/'paths.json')
    links=read(out/'links.json')
    result={}
    for k,row in rows.items():
        row['novelty']=old[k]['edges']['spectral'][0]
    for policy in ('intact','pool'):
        ordered={}
        for k,r in rows.items():
            with np.load(out/f'{k}.npz') as data:
                ordered[k]=rank(r,data,pred[k]['state'],policy=='intact')
        for budget in (323,349):
            base='E13' if budget==323 else 'E15add'
            selected={k:p[:len(paths[base][k])] for k,p in ordered.items()}
            tag=f'{policy}{budget}'
            stat,mapping=stats(rows,selected)
            stat['shortfalls']={k:len(paths[base][k])-len(p) for k,p in selected.items()
                                if len(p)<len(paths[base][k])}
            for prev in ('E13','E15strict','E15add'):
                previous={(k,int(i)) for k,v in links[prev].items() for i in v}
                now={(k,i) for k,v in mapping.items() for i in v}
                stat[prev]=dict(lost=len(previous-now),gained=len(now-previous),
                                preserved=len(previous&now))
            result[tag]=dict(scores=stat,paths=selected,links=mapping)
    save(out/'rank.json',result)


if __name__=='__main__':
    main(Path(sys.argv[1]))
