"""Estimate complete-interval confidence and repair releases without cascading edits."""
from collections import defaultdict
import numpy as np
from scipy.signal import find_peaks
from sklearn.ensemble import ExtraTreesClassifier
from acoustic import Clip
from sound_learn import link


class ReleaseClip(Clip):
    def __init__(self,path):
        super().__init__(path)
        v=self.data
        self.novelty=v['a'][:,1]+.045*v['s'][:,1]+.22*v['p'][:,1]
        idx,_=find_peaks(self.novelty,height=.20,distance=.010*self.rate/self.hop)
        self.local_peaks=self.grid[idx].tolist()
        self.x=v['x']
        self.cache={}

    def release_vector(self,end):
        if end in self.cache:
            return self.cache[end]
        i=self.ix(end)
        v=self.data
        x=self.x
        n=len(x)
        before=x[max(0,i-12):max(1,i)]
        after=x[i:min(n,i+12)]
        left,right=x[max(0,i-4)],x[min(n-1,i+4)]
        measurements=[]
        for j in (0,30,60):
            measurements.extend([before[:,j].max()-after[:,j].min(),right[j]-left[j],
                                 x[i,j+2],x[i,j+3],after[:,j+3].mean(),
                                 np.std(right[j+10:j+30]-left[j+10:j+30])])
        measurements.extend([before[:,-4].mean(),after[:,-4].mean(),v['p'][i,4],
                             v['z'][i,5],self.novelty[i]])
        self.cache[end]=measurements
        return measurements

    def scoring_vectors(self,pairs,attacks,releases):
        return [np.r_[self.vector(a,b,attacks,releases),self.release_vector(b)] for a,b in pairs]


def nearby_releases(clip,start,following,novelty,releases):
    sr=clip.rate
    hi=min(clip.frames-.025*sr,start+.75*sr,(following+.025*sr if following else start+.75*sr))
    lo=max(start+.016*sr, .025*sr)
    possible=set(novelty)|set(releases)|set(clip.local_peaks)
    useful=(b for b in possible if lo<=b<=hi)
    return sorted(sorted(useful,key=lambda b:(-clip.novelty[clip.ix(b)],b))[:14])


def model_fit(training):
    features,targets,weights=[],[],[]
    for clip,edges,events in training:
        certain=[e for e in events if not e['uncertain']]
        if not certain:
            continue
        ref=np.array([(e['start'],e['end']) for e in certain])
        for name in ('spectral','direct','adaptive'):
            attacks,releases=edges[name]
            pairs=[]
            for i,a in enumerate(attacks):
                nxt=attacks[i+1] if i+1<len(attacks) else None
                ends=nearby_releases(clip,a,nxt,edges['spectral'][1],releases)
                pairs.extend((a,b) for b in ends)
            vectors=clip.scoring_vectors(pairs,attacks,releases)
            tol=.03*clip.rate
            for (a,b),vector in zip(pairs,vectors,strict=True):
                da,db=np.abs(ref-[a,b]).T
                distance=min(np.maximum(da,db))
                known=(np.any(da<=tol) and np.any((ref[:,0]-tol<=b)&(b<=ref[:,1]+tol)))
                known |= bool(np.any((ref[:,0]<=a)&(b<=ref[:,1])))
                if not known and distance>tol:
                    continue
                features.append(vector)
                targets.append(int(distance<=tol))
                weights.append(1. if distance>tol else 1.25)
    model=ExtraTreesClassifier(n_estimators=144,min_samples_leaf=5,max_features=.65,
                               random_state=1515,n_jobs=2)
    model.fit(features,targets,sample_weight=weights)
    model.n_jobs=1
    return model


def scores_for(model,clip,pairs,attacks,releases):
    pairs=sorted(set(pairs))
    if not pairs:
        return {}
    result=model.predict_proba(clip.scoring_vectors(pairs,attacks,releases))[:,1]
    return {p:round(float(q),10) for p,q in zip(pairs,result,strict=True)}


def guard(old,end,next_attack,sr):
    return not (old is not None and next_attack is not None and
                old<=next_attack-.008*sr and end>next_attack+.005*sr)


def surviving(pool,quota,native=False):
    key='nativeScore' if native else 'confidence'
    return sorted(sorted(pool,key=lambda p:(-p[key],p['start'],p['end']))[:quota],
                  key=lambda p:p['start'])


def freeze_pool(clip,model,attacks,releases,novelty,older,newer):
    base={u['start']:u['end'] for u in older}
    reserved={end:start for start,end in base.items() if end is not None}
    proposed=defaultdict(list)
    rejected=defaultdict(list)
    for i,start in enumerate(attacks):
        nxt=attacks[i+1] if i+1<len(attacks) else None
        ends=nearby_releases(clip,start,nxt,novelty,releases)
        for end in ends:
            if end==base[start]:
                continue
            if end in reserved or not guard(base[start],end,nxt,clip.rate):
                rejected[start].append(dict(end=end,reason='assigned' if end in reserved else 'separation'))
                continue
            proposed[start].append(end)
    complete13=[(a,b) for a,b in base.items() if b is not None]
    complete14=[(u['start'],u['end']) for u in newer if u['end'] is not None]
    all_pairs=complete13+complete14+[(a,b) for a,ends in proposed.items() for b in ends]
    conf=scores_for(model,clip,all_pairs,attacks,releases)
    def row(a,b,source,native=None):
        return dict(start=a,end=b,confidence=conf[a,b],source=source,nativeScore=native)
    e13=[row(a,b,'E13') for a,b in complete13]
    e14=[]
    for u in newer:
        if u['end'] is not None:
            native=next(q['score'] for q in u['alternatives'] if q['selected'])
            e14.append(row(u['start'],u['end'],'E14',native))
    candidates={}
    for a,ends in proposed.items():
        rank=sorted((row(a,b,'learned-release' if b in releases else 'secondary-release') for b in ends),
                    key=lambda u:(-u['confidence'],u['end']))
        candidates[a]=rank[:4]
    return e13,e14,candidates,rejected,conf


def apply(attacks,base,options,edit_existing=True,keep_budget=True,donor_starts=None):
    """Choose local replacements, holding all other pairings fixed."""
    selected={p['start']:dict(p) for p in base}
    endings={p['end'] for p in base}
    neighbours={a:set(attacks[max(0,i-1):i]+attacks[i+1:i+2]) for i,a in enumerate(attacks)}
    changes=[]
    protected=set()
    if edit_existing:
        for start in attacks:
            old=selected.get(start)
            if old is None or old['confidence']>=.60 or start in protected:
                continue
            eligible=[p for p in options.get(start,[]) if p['end'] not in endings and
                      p['confidence']>=old['confidence']+.12]
            if eligible:
                proposal=eligible[0]
                selected[start]=proposal
                endings.add(proposal['end'])
                protected.update({start,*neighbours[start]})
                changes.append(dict(kind='move',previous=old,current=proposal))
    # A previous move reserves its adjacent intervals and avoids chained repairs.
    open_options=sorted((p for a in attacks if a not in selected for p in options.get(a,[])),
                        key=lambda p:(-p['confidence'],p['start'],p['end']))
    for p in open_options:
        start=p['start']
        if start in selected or start in protected or p['end'] in endings or p['confidence']<.35:
            continue
        donor=None
        if keep_budget:
            allowed=[d for a,d in selected.items() if a not in protected and a not in neighbours[start]
                     and (donor_starts is None or a in donor_starts)
                     and d['confidence']<.50 and p['confidence']>=d['confidence']+.12]
            if not allowed:
                continue
            donor=min(allowed,key=lambda d:(d['confidence'],d['start']))
            del selected[donor['start']]
            protected.update({donor['start'],*neighbours[donor['start']]})
        selected[start]=p
        endings.add(p['end'])
        protected.update({start,*neighbours[start]})
        changes.append(dict(kind='fill',current=p,donor=donor))
    return sorted(selected.values(),key=lambda p:p['start']),changes


def unrestricted_pool(attacks,base,options):
    """Score only, with distinct attacks and releases and no structural retention prior."""
    chosen={}
    endings=set()
    choices=[*base,*(p for opts in options.values() for p in opts)]
    for p in sorted(choices,key=lambda p:(-p['confidence'],p['start'],p['end'])):
        if p['start'] not in chosen and p['end'] not in endings:
            chosen[p['start']]=p
            endings.add(p['end'])
    # Populate unused original slots if several high-scoring alternatives competed.
    for p in base:
        if p['start'] not in chosen and p['end'] not in endings:
            chosen[p['start']]=p
            endings.add(p['end'])
    return list(chosen.values())
