"""Interval ranking and release assignment on the original sample grid."""
from collections import defaultdict
from functools import lru_cache
import numpy as np
from sklearn.ensemble import ExtraTreesRegressor, ExtraTreesClassifier
from sound_learn import anchor, interval, motion

CUTOFF = .34


class Clip:
    def __init__(self, path):
        with np.load(path) as file:
            self.data = {key:file[key] for key in ('t','x','p','z','a','s','sr','frames')}
        self.rate = int(self.data['sr'])
        self.frames = int(self.data['frames'])
        self.grid = self.data['t']
        self.hop = self.grid[1]
        x = self.data['x']
        self.level = x[:,[0,30,60]]
        self.shape = x[:,40:60]-x[:,30:31]
        self.pitch = x[:,-3]*500
        self.voiced = x[:,-4]
        self.base = lru_cache(maxsize=4096)(self.base)
        self.edge = lru_cache(maxsize=2048)(self.edge)
        self.family = lru_cache(maxsize=4096)(self.family)

    def ix(self, sample):
        return min(len(self.grid)-1, max(0, round(sample/self.hop)))

    def edge(self, sample, axis):
        i = self.ix(sample)
        before = max(0,i-8)
        after = min(len(self.grid)-1,i+8)
        v = self.data
        return np.r_[v['p'][i,axis],v['z'][i,axis],v['a'][i,axis],v['s'][i,axis],
                     self.level[after]-self.level[before],
                     np.abs(self.shape[after]-self.shape[before]).mean(),
                     v['x'][i,[2,3,32,33,62,63]],self.voiced[i]]

    def parts(self, a, b):
        i,j = self.ix(a),self.ix(b)
        inside = slice(i,max(i+1,j+1))
        left = slice(max(0,i-15),max(1,i))
        right = slice(j,min(j+15,len(self.grid)))
        return i,j,inside,left,right

    def base(self, a, b):
        i,j,inside,left,right = self.parts(a,b)
        y = self.level[inside]
        z = self.data['z'][inside,5]
        hz = self.pitch[inside]
        return np.r_[
            (b-a)*1000/self.rate, self.edge(a,0),self.edge(b,1),
            np.percentile(y,[10,50,90],axis=0).ravel(),
            np.median(y,axis=0)-np.r_[self.level[left].mean(axis=0)],
            np.median(y,axis=0)-self.level[right].mean(axis=0),
            np.abs(self.shape[j]-self.shape[i]).mean(),
            np.std(self.shape[inside],axis=0).mean(),self.voiced[inside].mean(),
            hz.std(),np.ptp(hz),z.min(),z.mean(),self.data['p'][inside,4].max(),
        ]

    def vector(self,a,b,on,off):
        def distance(candidates, sample, future):
            d = [(q-sample)*1000/self.rate for q in candidates if (q>sample if future else q<sample)]
            return (min if future else max)(d) if d else (900 if future else -900)
        next_on = distance(on,a,True)
        prev_off = distance(off,b,False)
        return np.r_[self.base(a,b),next_on,prev_off,
                     (b-a)*1000/self.rate-next_on,
                     sum(a<q<b for q in on),sum(a<q<b for q in off)]

    def family(self,a,b,enhanced):
        base = interval(self.data,a,b)
        if not enhanced:
            return base
        i,j,inside,left,right = self.parts(a,b)
        x = self.data['x']
        v = self.pitch[inside]
        mel = self.shape[inside]
        # Smooth the absolute envelope and sample it at F0-related frequencies.
        frequencies = np.clip(v[:,None],55,700)*np.array([1,2,3,4,5,6,8,10])
        u = np.clip(21*np.log1p(frequencies/700)/np.log1p(10000/700)-1,0,18.999)
        k = u.astype(int)
        harmonic = np.take_along_axis(mel,k,axis=1)*(1-u+k)
        harmonic += np.take_along_axis(mel,k+1,axis=1)*(u-k)
        harmonic -= harmonic[:,:1]
        voiced = harmonic[v>0]
        harmonic_stats = np.median(voiced,axis=0) if len(voiced) else np.zeros(8)
        neighbours = (self.shape[left].mean(axis=0)+self.shape[right].mean(axis=0))/2
        noise = x[:,[1,2,3,8,9,31,32,33,38,61,62,63,68]]
        return np.r_[base, self.base(a,b), harmonic_stats, mel.mean(axis=0)-neighbours,
                     np.percentile(noise[inside],[10,90],axis=0).ravel(),
                     noise[right].max(axis=0)-noise[inside].mean(axis=0),
                     self.voiced[left].mean(),self.voiced[right].mean(),
                     np.diff(self.level[inside],axis=0).var(axis=0) if j>i else np.zeros(3)]

    def attributes(self,sample):
        m = motion(self.data,sample)
        return dict(m, pitchChange=None if m.get('semitones') is None else abs(m['semitones'])>1,
                    interruption=None if 'dipDb' not in m else m['dipDb']>=16)


def allowed(on,off,rate):
    for i,a in enumerate(on):
        nxt = on[i+1] if i+1<len(on) else a+.9*rate
        for b in off:
            if a+.012*rate<=b<=min(a+.9*rate,nxt+.14*rate):
                yield a,b


def train_pairs(rows):
    features, targets = [], []
    for clip,edges,events in rows:
        trusted = [e for e in events if not e['uncertain']]
        streams = [edges[key] for key in ('direct','adaptive','spectral')]
        # Using the fixed streams plus a pooled training stream prevents E13
        # out-of-fold predictions from other folds leaking outer test labels.
        streams.append([sorted(set().union(*(s[k] for s in streams))) for k in range(2)])
        for on,off in streams:
            for a,b in allowed(on,off,clip.rate):
                err = min((max(abs(a-r['start']),abs(b-r['end'])) for r in trusted),default=np.inf)
                if err>.05*clip.rate and not any(
                    r['start']<=a and b<=r['end'] or
                    abs(a-r['start'])<=.025*clip.rate and
                    any(q['start']<=b<=q['end'] for q in trusted) for r in trusted):
                    continue
                features.append(clip.vector(a,b,on,off))
                targets.append(1 if err<=.020*clip.rate else .72 if err<=.030*clip.rate else 0)
    return ExtraTreesRegressor(n_estimators=100,min_samples_leaf=4,max_features=.65,
                               random_state=1414,n_jobs=2).fit(features,targets)


def predict_pairs(clip,model,on,off,pairs):
    if not pairs:
        return {}
    values = model.predict([clip.vector(a,b,on,off) for a,b in pairs])
    return dict(zip(pairs,values))


def optimize(on, off, scores, thresholds, local=False):
    """Match ordered releases, with free skips and free overlap of selected spans."""
    if local:
        chosen = {}
        for a,b in sorted(scores,key=lambda p:(-scores[p]+thresholds[p],p)):
            if a not in chosen and b not in chosen.values() and scores[a,b]>thresholds[a,b]:
                chosen[a] = b
        return chosen
    values = np.zeros((len(on)+1,len(off)+1))
    steps = np.zeros_like(values,int)
    for i,a in enumerate(on,1):
        for j,b in enumerate(off,1):
            pair = (a,b)
            weight = scores.get(pair,-1)-thresholds.get(pair,0)
            choices = (values[i-1,j],values[i,j-1],values[i-1,j-1]+weight)
            step = int(np.argmax(choices))
            values[i,j] = choices[step]
            steps[i,j] = step
    i,j = len(on),len(off)
    pairs = {}
    while i and j:
        step = steps[i,j]
        if step==2:
            pairs[on[i-1]]=off[j-1]
        i -= step!=1
        j -= step!=0
    return pairs


def intervals(clip,model,edges,recover=0,local=False):
    on,off = [list(seq) for seq in edges['learned']]
    base_on,base_off = set(on),set(off)
    pairs = list(allowed(on,off,clip.rate))
    scores = predict_pairs(clip,model,on,off,pairs)
    thresholds = {p:CUTOFF for p in scores}
    initial = optimize(on,off,scores,thresholds)
    scale = clip.rate/1000
    if recover:
        extra = []
        for i,a in enumerate(on):
            current = initial.get(a)
            if current is not None and scores[a,current]>=.60:
                continue
            next_on = on[i+1] if i+1<len(on) else a+650*scale
            eligible = [b for b in edges['spectral'][1] if a+16*scale<=b<=min(a+650*scale,next_on+85*scale)
                        and all(abs(b-q)>10*scale for q in base_off)]
            proposed = predict_pairs(clip,model,on,off,[(a,b) for b in eligible])
            for pair,value in sorted(proposed.items(),key=lambda item:-item[1])[:2]:
                extra.append((pair,value,.48))
        if recover==2:
            for b in off:
                if b in initial.values():
                    continue
                nearby = [a for a in edges['spectral'][0] if b-380*scale<=a<=b-20*scale and
                          all(abs(a-q)>19*scale for q in base_on)]
                proposed = predict_pairs(clip,model,on,off,[(a,b) for a in nearby])
                if proposed:
                    pair,value = max(proposed.items(),key=lambda item:item[1])
                    extra.append((pair,value,.57))
        for (a,b),score,floor in extra:
            scores[a,b]=score
            thresholds[a,b]=floor
        on=sorted(set(on)|{a for a,b in scores})
        off=sorted(set(off)|{b for a,b in scores})
    selected = optimize(on,off,scores,thresholds,local)
    nodes = []
    alternatives = defaultdict(list)
    for (a,b),value in sorted(scores.items(),key=lambda item:(item[0][0],-item[1])):
        alternatives[a].append(dict(end=b,score=float(value),selected=selected.get(a)==b,
                                    source='learned' if b in base_off else 'novelty'))
    for a in sorted(base_on|set(selected)):
        end=selected.get(a)
        nodes.append(dict(start=a,end=end,onSource='learned' if a in base_on else 'novelty',
                          offSource=None if end is None else 'learned' if end in base_off else 'novelty',
                          score=None if end is None else float(scores[a,end]),
                          alternatives=alternatives[a]))
    open_releases = sorted(base_off-set(selected.values()))
    return dict(units=nodes,openReleases=open_releases,
                provisionalStarts={a:p for a,p in alternatives.items() if a not in base_on and a not in selected},
                allowed=pairs if recover==0 else list(scores))


def train_class(rows):
    train = [(clip,e,anchor(e['label'])) for clip,_,events in rows for e in events if not e['uncertain']]
    known = [(clip,e,family) for clip,e,family in train if family!='open']
    def fit(domain, enhanced, labels, weight):
        return ExtraTreesClassifier(n_estimators=160,min_samples_leaf=2,class_weight=weight,
                                    random_state=1319,n_jobs=1).fit(
            [c.family(e['start'],e['end'],enhanced) for c,e,k in domain],labels)
    enhanced = fit(known,True,[k for c,e,k in known],
                   {'nasal':4,'closure':3,'noise':1,'breath':1.4,'vowel':1})
    base = fit(known,False,[k for c,e,k in known],'balanced')
    literal = fit(train,False,[e['label'] for c,e,k in train],'balanced')
    return base,enhanced,literal


def classify(clip, spans, models):
    if not spans:
        return []
    base,enhanced,literal=models
    x=[clip.family(a,b,False) for a,b in spans]
    y=[clip.family(a,b,True) for a,b in spans]
    result=[]
    for p,q,l in zip(base.predict_proba(x),enhanced.predict_proba(y),literal.predict_proba(x)):
        family=base.classes_[p.argmax()]
        if not (family in ('vowel','noise','breath') and p.max()>=.82):
            mix=.28*p+.72*q
        else:
            mix=p
        result.append(dict(coarse=base.classes_[mix.argmax()],probability=dict(zip(base.classes_,mix)),
                           enhanced=enhanced.classes_[q.argmax()],baseline=family,
                           accepted=base.classes_[mix.argmax()] if mix.max()>=.53 else 'unknown',
                           literal=literal.classes_[l.argmax()],strength=float(l.max())))
    return result
