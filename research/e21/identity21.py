"""Small acoustic family probes using cached source-rate observations."""
from collections import Counter, defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from scipy.fft import dct
from sklearn.discriminant_analysis import LinearDiscriminantAnalysis
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from attributes import FAMILIES, describe
from continuity import context
from sound_inputs import R, read, save
from sound_learn import anchor
from states import load_rows

E16 = R/'runs/e16'
E17 = R/'runs/e17'
E20 = R/'runs/e20'
PAIRS = (('nasal','vowel'),('closure','noise'))


class Features:
    def __init__(self,row):
        self.rate = row['sr']
        self.t = row['t']
        x = self.x = row['x']
        p = row['p']
        shape = x[:,40:60]-x[:,30:31]
        long = x[:,70:90]-x[:,60:61]
        self.harmonic = context(x)[:,30:40]
        # Mel envelope shape remains distinct from harmonic samples and F0.
        self.shape = np.c_[dct(shape,axis=1,norm='ortho')[:,1:10],
                           dct(long,axis=1,norm='ortho')[:,1:5]]
        self.physical = np.c_[x[:,0],x[:,1],x[:,2:6],x[:,6:10]-x[:,0:1],
                              x[:,31:34],x[:,-4],p[:,4]]
        self.grid = np.c_[self.shape,self.physical,self.harmonic]
        pitch = x[:,-3]*500
        voiced = pitch[pitch>0]
        self.register = float(np.median(voiced)) if len(voiced) else None

    def segment(self,a,b):
        i,j=self.t.searchsorted([a,b])
        i=min(i,len(self.t)-1)
        return slice(i,max(i+1,j))

    def embed(self,a,b):
        whole=self.segment(a,b)
        mid=self.grid[whole]
        isolates=np.r_[mid.mean(0),mid.std(0)]
        result={}
        result['isolated']=isolates
        thirds=np.linspace(a,b,4)
        onset,body,release=[self.grid[self.segment(l,r)].mean(0) for l,r in zip(thirds,thirds[1:])]
        # Context deltas preserve whether the interval behaves like a closure
        # followed by a burst, a sustained resonance, or a decaying noise tail.
        l=self.grid[self.segment(a-.038*self.rate,a-.008*self.rate)].mean(0)
        r=self.grid[self.segment(b+.008*self.rate,b+.038*self.rate)].mean(0)
        length=np.log1p(1000*(b-a)/self.rate)
        trajectory=np.r_[isolates,onset-body,release-body,length]
        result['trajectory']=trajectory
        result['context']=np.r_[trajectory,onset-l,r-release]
        pitch=self.x[whole,-3]*500
        voiced=pitch[pitch>0]
        hz=float(np.median(voiced)) if len(voiced) else None
        register=('unvoiced' if hz is None else 'upper' if self.register is not None
                  and hz>self.register*1.12 else 'lower')
        info=dict(pitchHz=hz,pitchCoverage=float(np.mean(pitch>0)),register=register,
                  durationMs=1000*(b-a)/self.rate,attackRiseDb=float(onset[13]-l[13]),
                  releaseFallDb=float(release[13]-r[13]),
                  envelopeMotion=float(np.std(release[:9]-onset[:9])),
                  harmonicMotion=float(np.std(release[-10:]-onset[-10:])))
        return result,info


def fit(rows,kind):
    return make_pipeline(StandardScaler(),LinearDiscriminantAnalysis(solver='lsqr',
              shrinkage='auto',priors=np.ones(len({p['family'] for p in rows}))/
                                        len({p['family'] for p in rows}))).fit(
              [p['features'][kind] for p in rows],[p['family'] for p in rows])


def report(pairs):
    a=describe(pairs)
    observed=[v['recall'] for v in a['classScores'].values() if v['reference']]
    a['balancedAccuracy']=sum(observed)/max(1,len(observed))
    a['abstentions']=a['unknown']+a['missing']
    return a


def dist_map(model,rows,kind):
    return [dict(zip(model.classes_,p)) for p in model.predict_proba([q['features'][kind] for q in rows])] if rows else []


def top(scores):
    ordered=sorted(scores,key=lambda k:-scores[k])
    return ordered[0], float(scores[ordered[0]]-scores[ordered[1]]) if len(ordered)>1 else 0.


def collect(rows,cache):
    legacy={(q['clip'],str(q['id'])):q for q in read(E16/'cues.json')}
    out=[]
    for k,r in rows.items():
        for e in r['events']:
            f=anchor(e['label'])
            if e['uncertain'] or f not in FAMILIES:
                continue
            bounds=(e['start'],e['end'])
            features,physical=cache[k].embed(*bounds)
            old=legacy[k,str(e['id'])]
            out.append(dict(clip=k,song=r['song'],lane=r['lane'],id=e['id'],family=f,
                 literal=e['label'],bounds=bounds,master=[e['masterStart'],e['masterEnd']],
                 features=features,physical=physical,prior=old['probabilities']))
    return out


def reproduced():
    d=read(E20/'families.json')['oraclePairwise']
    expected={
      'nasal-vowel': {'E16-pair':(0,89),'spectral':(7,79),'trajectory':(5,84)},
      'closure-noise': {'E16-pair':(3,48),'trajectory':(6,42)}}
    for named,methods in expected.items():
        pair=named.split('-')
        for k,hit in methods.items():
            assert tuple(d[named]['methods'][k]['classScores'][f]['hit'] for f in pair)==hit
    return d


def guarded(frozen,isolated,temporal):
    """Keep uncertain candidates open unless two views agree on a strong alternative."""
    original,margin=top(frozen)
    choice,_=top(temporal)
    if choice==original or margin>=.32 or temporal[choice]<.78 or top(isolated)[0]!=choice:
        return dict(frozen)
    output={k:.40*float(frozen[k])+.60*float(temporal[k]) for k in FAMILIES}
    return output


def metrics(rows,names):
    return {n:report([(r['family'],r['predictions'][n]) for r in rows]) for n in names}


def main(out):
    start=time.perf_counter()
    rows=load_rows()
    feat={k:Features(r) for k,r in rows.items()}
    materials=collect(rows,feat)
    assert len(materials)==175
    known=list(PAIRS)+[FAMILIES]
    methods=('E16','isolated','trajectory','context','contextSelective')
    tasks={}
    for pair in known:
        data=[r for r in materials if r['family'] in pair]
        labels='-'.join(pair)
        results=[]
        for song in sorted({r['song'] for r in data}):
            training=[r for r in data if r['song']!=song]
            test=[r for r in data if r['song']==song]
            models={name:fit(training,name) for name in ('isolated','trajectory','context')}
            scores={name:dist_map(m,test,name) for name,m in models.items()}
            # Keep the trained model fixed and perturb only the observation geometry.
            inset=[]
            for r in test:
                a,b=r['bounds']
                rate=rows[r['clip']]['sr']
                trim=min(round(.020*rate),(b-a)//4)
                embed,_=feat[r['clip']].embed(a+trim,b-trim)
                inset.append(dict(features=embed))
            trimmed=dist_map(models['isolated'],inset,'isolated')
            for i,r in enumerate(test):
                base={k:r['prior'][k] for k in pair}
                scores_r={name:val[i] for name,val in scores.items()}
                pred={k:top(v)[0] for k,v in scores_r.items()}
                pred['E16']=top(base)[0]
                pred['isolatedInset']=top(trimmed[i])[0]
                lead,margin=top(scores_r['context'])
                pred['contextSelective']=lead if scores_r['context'][lead]>=.72 and margin>=.25 else 'unknown'
                item={k:v for k,v in r.items() if k!='features'}
                results.append(dict(**item,predictions=pred,probability=scores_r))
        used=(*methods,'isolatedInset')
        summary=metrics(results,used)
        if tuple(pair)==FAMILIES:
            assert summary['E16']['correct']==144
        tasks[labels]=dict(summary=summary,perRecording={s:metrics(
                   [r for r in results if r['song']==s],used) for s in sorted({r['song'] for r in results})},
                   items=results)
    save(out/'identity.json',dict(frozenPairs=reproduced(),comparisons=tasks,
         qualification='Single-listener literal cues. Training uses other recordings. '
         'Paired-family and supplied-span scores do not certify segmentation or phone identity.'))
    save(out/'identity-cost.json',dict(seconds=time.perf_counter()-start,
                                       peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Identity classifications',len(materials),flush=True)


if __name__=='__main__':
    main(Path(sys.argv[1]))
