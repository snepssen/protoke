"""E13 recording-held-out acoustic event learning. ASR and lyrics are inaccessible here."""
from pathlib import Path
import json
import re
import sys
import numpy as np
from scipy.ndimage import maximum_filter1d, minimum_filter1d
from sklearn.ensemble import ExtraTreesClassifier
from sound_inputs import W, ORIGINAL, save, read, require, digest, B
from features import adjacent, peaks

METHODS = ('spectral','direct','continuity','adaptive','level','learned')
SEED = 1319


def lock():
    files = [W/'inputs.json', W/'phrases.json', ORIGINAL/'reviewed.json', ORIGINAL/'master.json',
             B/'listening-key.json', *map(Path, ['SOUND_PROTOCOL.md','sound_inputs.py',
             'sound_intake.py','sound_learn.py'])]
    require(digest(W/'phrases.json') == '97e71633f9c4d9c48e5d99dd95b59a7ad03a02166f2347335ac5be3fe8f36bd3','phrases')
    return {str(f): digest(f) for f in files}


def anchor(label):
    # Literal, conservative cues only. Unrecognised strings retain their full form.
    q = label.strip().lower()
    if q in ('inhalation','[inhalation]'):
        return 'breath'
    if q in 's ss sh f ff th h ss/z z/s(stronger)'.split():
        return 'noise'
    if q in 'p t k d g c/k'.split():
        return 'closure'
    if q in ('m','mm','n',"'m"):
        return 'nasal'
    if q.startswith(('eh or uh','ah (','oh (','ah(','euh echoey','+ay >')):
        return 'vowel'
    if re.fullmatch(r"[aeiou]+[hy]*(?:/[aeiou]+[hy]*)?", q):
        return 'vowel'
    return 'open'


def frame_features(v):
    x,p,z,a,c,s = [v[k] for k in ('x','p','z','a','c','s')]
    level = [x[:,0]]
    shape = x[:,40:60]-x[:,30:31]
    spectral = [x[:,1:10], x[:,31:40], x[:,-4:], c[:,44:62], p, z[:,[0,1,5]], a, s]
    for lag in (3,9,20):
        l,r = adjacent(x[:,0],-lag), adjacent(x[:,0],lag)
        level.extend([l,r,r-l,np.minimum(l,r)-x[:,0],
                      maximum_filter1d(x[:,0],2*lag+1)-minimum_filter1d(x[:,0],2*lag+1)])
        spectral.extend([np.std(adjacent(shape,lag)-adjacent(shape,-lag),axis=1),
                         adjacent(p[:,:2],-lag),adjacent(p[:,:2],lag)])
    return np.column_stack(level).astype('f'), np.column_stack(level+spectral).astype('f')


def edge_data(v, events):
    sr, t = v['sr'], v['t']
    valid = [e for e in events if not e['uncertain']]
    inside = np.zeros(len(t),bool)
    dist = np.full((len(t),2),np.inf)
    for e in valid:
        inside |= (t>=e['start']) & (t<e['end'])
        for j,k in enumerate(('start','end')):
            dist[:,j] = np.minimum(dist[:,j],abs(t-e[k])*1000/sr)
    keep = (inside | (dist.min(1)<=12)) & (t>.025*sr) & (t<v['frames']-.025*sr)
    keep &= ~np.any((dist>12)&(dist<22),axis=1)
    ix = np.flatnonzero(keep & (np.arange(len(t))%2 == 0))
    return ix,(dist[ix]<=12).astype(int)


def interval(v, start, end):
    lo,hi = v['t'].searchsorted([start,end])
    ix = slice(lo,max(lo+1,hi))
    x = v['x'][ix]
    z = np.column_stack([x[:,1:6],x[:,6:10]-x[:,0:1],x[:,31:36],
                         x[:,40:60]-x[:,30:31],x[:,-4:],v['p'][ix,2:]])
    return np.r_[np.mean(z,0),np.std(z,0),np.percentile(z,[15,85],axis=0).ravel()]


def motion(v, sample):
    sr,t,x,p,z = [v[k] for k in ('sr','t','x','p','z')]
    dt = (t-sample)*1000/sr
    mid = abs(dt)<=18
    left,right = (dt>=-55)&(dt<=-18),(dt>=18)&(dt<=55)
    if not (mid.any() and left.any() and right.any()):
        return dict(kind='unknown')
    hz = x[:,-3]*500
    a,b = [np.median(hz[m & (hz>0)]) if np.any(m & (hz>0)) else 0 for m in (left,right)]
    shift = float(12*np.log2(b/a)) if a and b else None
    dip = float(min(np.max(x[left,0]),np.max(x[right,0]))-np.min(x[mid,0]))
    hiss = float(np.max(p[mid,4]))
    continuity = float(np.min(z[mid,5]))
    renewed = dip>=8 or hiss>=.6 or (continuity<.28 and np.max(p[mid,0])>=.55)
    kind = ('renewal' if renewed else 'pitch' if shift is not None and abs(shift)>=.6
            else 'continuous' if shift is not None else 'unknown')
    return dict(kind=kind, semitones=shift, dipDb=dip, frication=hiss, continuity=continuity)


def link(edges, sr):
    # A release is used at most once. Do not invent a release from the next onset.
    starts, ends = edges
    used = set()
    for i,on in enumerate(starts):
        nxt = starts[i+1] if i+1<len(starts) else None
        candidates = [b for b in ends if b not in used and b>=on+.012*sr and
                      (nxt is None or b<=nxt+.020*sr)]
        off = min(candidates) if candidates else None
        if off is not None:
            used.add(off)
        yield dict(id=i+1,start=on,end=off)


def detect_new(model, f, v):
    sr,t = v['sr'], v['t']
    probs = np.column_stack([p[:,1] for p in model.predict_proba(f)])
    idx = peaks(probs,.38,t[1]/sr)
    return [t[i[(t[i]>.025*sr)&(t[i]<v['frames']-.025*sr)]].tolist() for i in idx]


def train(rows):
    idx = [r['ix'] for r in rows]
    labels = np.vstack([r['y'] for r in rows])
    return [ExtraTreesClassifier(n_estimators=80,min_samples_leaf=8,max_features=.35,
            random_state=SEED,n_jobs=2).fit(np.vstack([r['f'][j][i] for r,i in zip(rows,idx)]),labels)
            for j in range(2)]


def classifiers(rows):
    samples = [s for r in rows for s in r['samples'] if not s['uncertain']]
    known = [s for s in samples if s['anchor']!='open']
    def fit(domain, key, field):
        return ExtraTreesClassifier(n_estimators=160,min_samples_leaf=2,class_weight='balanced',
            random_state=SEED,n_jobs=1).fit([s[field] for s in domain],[s[key] for s in domain])
    return fit(known,'anchor','ms'),fit(known,'anchor','vector'),fit(samples,'literal','vector')


def predictions(ms, spec, literal, samples):
    if not samples:
        return []
    x = [s['vector'] for s in samples]
    duration = ms.predict([s['ms'] for s in samples])
    coarse = spec.predict_proba(x)
    text = literal.predict_proba(x)
    return [dict(duration=d, coarse=spec.classes_[a.argmax()], probability=dict(zip(spec.classes_,a)),
                 literal=literal.classes_[b.argmax()], strength=b.max())
            for d,a,b in zip(duration,coarse,text)]


def sample(v, e):
    return dict(vector=interval(v,e['start'],e['end']),ms=[(e['end']-e['start'])*1000/v['sr']])


def records():
    result = []
    for row in read(ORIGINAL/'master.json'):
        name = row['clip']
        with np.load(W/(name+'.npz')) as file:
            v = {k:file[k] for k in file.files if k!='lp'}
        v.update(sr=int(v['sr']),frames=int(v['frames']))
        require(row['reviewed'] and row['rate']==v['sr'] and
                all(e['lane']==str(v['lane']) for e in row['events']),name)
        ix,y = edge_data(v,row['events'])
        samples = [dict(**sample(v,e),literal=e['label'],anchor=anchor(e['label']),
                        uncertain=e['uncertain']) for e in row['events']]
        result.append(dict(name=name,song=row['song'],v=v,f=frame_features(v),ix=ix,y=y,
                           samples=samples, events=row['events']))
    return result


def controls(model):
    from samples import fixtures
    from continuity import direct, context, Model, measure
    from edges import adaptive
    m = Model()
    output = []
    for f in fixtures('test'):
        t,x,s = measure(f.x,f.sr)
        p = direct(x)
        z = m(x,p)
        v = dict(t=t,x=x,p=p,z=z,a=adaptive(x,p,z),c=context(x),s=s,sr=f.sr,frames=len(f.x))
        attack,release = detect_new(model,frame_features(v)[1],v)
        output.append(dict(name=f.name,group=f.group,sr=f.sr,events=f.events,attacks=attack,
                           releases=release,motion=[motion(v,i) for i in attack]))
    return output


def main():
    if 'lock' in sys.argv:
        require(not (W/'lock.json').exists(),'existing lock')
        save(W/'lock.json',lock())
        return
    require(read(W/'lock.json') == lock(),'frozen inputs')
    for f,h in read(W/'inputs.json')['filesInRun'].items():
        require(digest(W/f)==h,f)
    rows = records()
    out, truth = {}, {}
    for song in sorted({r['song'] for r in rows}):
        tr = [r for r in rows if r['song']!=song]
        test = [r for r in rows if r['song']==song]
        require(len(tr)==54 and len(test)==9,'fold')
        models = train(tr)
        ms,spec,literal = classifiers(tr)
        for r in test:
            v,name = r['v'],r['name']
            pred = json.loads(str(v['pred']))
            for tag,m,f in zip(('level','learned'),models,r['f']):
                pred[tag]=detect_new(m,f,v)
            units = list(link(pred['learned'],v['sr']))
            complete = [u for u in units if u['end'] is not None]
            for u,a in zip(complete,predictions(ms,spec,literal,[sample(v,i) for i in complete])):
                u['sound'] = a
            for u in units:
                u['motion'] = motion(v,u['start'])
                u['extended'] = u['end'] is not None and u['end']-u['start']>=.35*v['sr']
            out[name]=dict(song=song,sr=v['sr'],lane=str(v['lane']),edges=pred,units=units)
            # Reference-conditioned diagnostics live only in a separate scoring file.
            truth[name]=[dict(**a, anchor=s['anchor'], seen=s['literal'] in literal.classes_,
                             motion=motion(v,e['start'])) for a,s,e in zip(
                predictions(ms,spec,literal,r['samples']),r['samples'],r['events'])]
        print('held out',song,flush=True)
    save(W/'acoustic.json',out)
    save(W/'oracle.json',truth)
    save(W/'controls.json',controls(train(rows)[1]))


if __name__ == '__main__':
    main()
