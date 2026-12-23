"""Measure expressive motion separately from articulation and recurring pattern evidence."""
from collections import Counter, defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from controls import apply, crossed, measured, TAGS
from continuity import context
from scipy.ndimage import uniform_filter1d
from scipy.signal import resample
from samples import fixtures, read as load_audio
from sound_inputs import R, read, save
from sound_score import assign
from states import fit, load_rows, shift

E16=R/'runs/e16'
E17=R/'runs/e17'
E20=R/'runs/e20'


def descriptors(row,coherence,renewal):
    x,p,t=row['x'],row['p'],row['t']
    hop=t[1]-t[0]
    sr=row['sr']
    near=max(1,round(.012*sr/hop))
    far=max(near+1,round(.023*sr/hop))
    f=x[:,-3]
    voiced=x[:,-4]>.5
    smooth=uniform_filter1d(x[:,0],size=2*near+1)
    before,after=shift(smooth,-far),shift(smooth,far)
    centre=np.min(np.stack([shift(x[:,0],i) for i in range(-near,near+1)]),axis=0)
    dip=np.minimum(before,after)-centre
    shape=x[:,40:60]-x[:,30:31]
    harmonic=context(x)[:,30:40]
    voiced_pair=shift(voiced,-far)&shift(voiced,far)
    pitch=12*np.log2(shift(f,far).clip(.01)/shift(f,-far).clip(.01))
    fit=np.std(shift(shape,far)-shift(shape,-far),axis=1)
    rel=np.std(shift(harmonic,far)-shift(harmonic,-far),axis=1)
    # A missing track has no finite pitch step. No F0-derived value creates a cut.
    return dict(pitchStep=np.where(voiced_pair,pitch,np.nan),levelChange=after-before, dip=dip,
        shapeMovement=fit,harmonicMovement=rel,continuity=coherence[:,3],renewal=renewal,
        voicing=voiced.astype('f'),frication=p[:,4],attack=p[:,0],release=p[:,1])


def gate(row,desc,events):
    # Reconsider a candidate only if neighbouring support is coherent.
    # Shared pitch motion or long coherence by itself cannot veto a strong physical attack.
    kept=[]
    for p in events:
        idx=int(row['t'].searchsorted(p))
        i,j=max(0,idx-3),min(len(row['t']),idx+4)
        take=lambda n,fn=float: fn(desc[n][min(idx,len(row['t'])-1)])
        coherent=take('continuity')>=.78
        dip=float(max(desc['dip'][i:j]))
        hiss=float(max(desc['frication'][i:j]))
        attack=float(max(desc['attack'][i:j]))
        shape=float(max(desc['shapeMovement'][i:j]))
        evidence=dip>=14. or (hiss>=.68 and attack>=.34) or (shape>=10 and attack>=.52)
        if not coherent or evidence:
            kept.append(p)
    return kept


class Pattern:
    def __init__(self,row):
        self.row=row
        self.shape=row['x'][:,40:60]-row['x'][:,30:31]
        self.harmonic=context(row['x'])[:,30:40]

    def embed(self,a,b):
        t=self.row['t']
        i,j=t.searchsorted([a,b])
        j=min(len(t),max(i+1,j))
        raw=self.shape[i:j]
        fine=self.harmonic[i:j]
        if not len(raw):
            return None
        u=np.linspace(0,len(raw)-1,7)
        phase=lambda a: np.stack([np.interp(u,np.arange(len(a)),p) for p in a.T],axis=1)
        shape=phase(raw)
        harmonic=phase(fine)
        # Pitch-relative, duration-normalised phase shape plus early/late contrast.
        motion=np.r_[shape[0]-shape[3],shape[-1]-shape[3]]
        dyna=np.r_[shape.ravel(),.65*harmonic.ravel(),1.2*motion]
        return raw.mean(0),dyna


def distances(a,b):
    return [float(np.mean(np.abs(x-y))) for x,y in zip(a,b)]


def pattern_decisions(row,fixture):
    # Read the source cut ordering only to define comparisons, never infer lyrics.
    spans=fixture.events
    feature=Pattern(row)
    result=[]
    vec=[feature.embed(a,b) for a,b,_ in spans]
    for i,(_,_,label) in enumerate(spans):
        if label!='repeat':
            continue
        positive={1:0,2:0,5:4}[i]
        negative=3 if i<3 else 0
        if not all(vec[z] is not None for z in [i,positive,negative]):
            continue
        same=distances(vec[i],vec[positive])
        different=distances(vec[i],vec[negative])
        result.append(dict(fixture=fixture.name,id=i,prototype=positive,alternative=negative,
                           samples=[list(spans[j][:2]) for j in (positive,i,negative)],
                           same=same,other=different,better=[a<b for a,b in zip(same,different)]))
    return result


def controlled_vowels():
    """Analytic harmonic envelope changes, separate from natural phone truth."""
    sr=44100
    t=np.arange(sr)/sr-.5
    for kind in ('glide-up','glide-down','vibrato','warble','diphthong-like','vowel-envelope-step',
                 'nasal-like-to-open','vowel-restart-flat','vowel-restart-pitch'):
        freq=np.full(len(t),190.)
        if kind in ('glide-up','glide-down'):
            freq+=(100 if kind=='glide-up' else -95)*t
        if kind in ('vibrato','warble'):
            freq+=9*np.sin(t*35) if kind=='vibrato' else 17*np.sin(t*28)*np.cos(t*41)
        if kind=='vowel-restart-pitch':
            freq+=50*np.clip(t/.020+.5,0,1)
        phase=np.cumsum(2*np.pi*freq/sr)
        slow=np.clip((t+.16)/.32,0,1)
        fast=np.clip((t+.010)/.020,0,1)
        if kind=='diphthong-like':
            morph=slow
        elif kind in ('vowel-envelope-step','nasal-like-to-open'):
            morph=fast
        else:
            morph=np.zeros(len(t))
        y=np.zeros(len(t))
        for h in range(1,13):
            prime=np.exp(-((h-3.)/2.)**2)+.50*np.exp(-((h-9.)/2.)**2)+.15
            alt=.15+np.exp(-((h-6.)/2.)**2) if kind!='nasal-like-to-open' else (
                .20+np.exp(-((h-4.)/3.)**2))
            if kind=='nasal-like-to-open':
                prime=.06+np.exp(-((h-1.6)/1.2)**2)
            y+=np.sin(phase*h)*((1-morph)*prime+morph*alt)/max(h,2)
        y*=.25
        if 'restart' in kind:
            y*=np.clip((abs(t)-.005)/.006,0,1)
        yield kind, measured(y.astype('f'),sr)


def transformed_controls():
    file=R/'runs/e9/takes/clocked.wav'
    if not file.is_file():
        file=R/'derived/e6-fixtures/takes/clocked.wav'
    data,sr=load_audio(file)
    feature=Pattern(measured(data,sr))
    t=feature.row['t']
    power=feature.row['x'][:,0]
    candidates=[int(t[i]) for i in np.flatnonzero(power>-16) if .20*sr<t[i]<len(data)-.30*sr]
    a=candidates[len(candidates)//4]
    b=candidates[(len(candidates)*3)//4]
    block=int(.125*sr)
    query=data[a:a+block]
    other=data[b:b+block]
    def vector(v):
        pad=int(sr*.10)
        r=measured(np.pad(v,(pad,pad)),sr)
        return Pattern(r).embed(pad,pad+len(v))
    base,unrelated=vector(query),vector(other)
    examples={}
    for name,q in [('gain',query*.32),('shorter_speed_and_pitch',resample(query,int(.82*len(query)))),
                   ('longer_speed_and_pitch',resample(query,int(1.19*len(query)))),
                   ('distortion',np.tanh(query*6)/3)]:
        value=vector(q)
        examples[name]=dict(same=distances(base,value),other=distances(unrelated,value))
    return examples


def natural_no(case):
    """Rank later protected occurrences around one seeded, reviewed No."""
    first,*reference=case['reference']
    rate=case['masterRate']
    with np.load(R/'runs/e12/03.npz') as raw:
        feature=Pattern(dict(x=raw['x'],t=raw['t']))
        seeded=feature.embed(*first)
        assert seeded is not None
        choices=[]
        for a,b in case['selected']:
            if a<first[1] or not .07*rate<=b-a<=.46*rate:
                continue
            vec=feature.embed(a,b)
            if vec is None:
                continue
            closest=min(reference,key=lambda r:abs(a-r[0]))
            match=abs(a-closest[0])<=.075*rate and min(b,closest[1])>max(a,closest[0])
            choices.append(dict(master=[a,b],distance=distances(seeded,vec),
                reviewedOnset=closest[0] if match else None))
    return dict(seed=first,reference=reference,choices=choices,
        staticRank=[p['master'][0] for p in sorted(choices,key=lambda p:p['distance'][0])],
        temporalRank=[p['master'][0] for p in sorted(choices,key=lambda p:p['distance'][1])],
        qualification='Retrospective seeded query. Unmatched candidates have unknown identity.')


def main(out):
    start=time.perf_counter()
    rows=list(load_rows().values())
    models=[fit(rows,b) for b in (False,True)]
    stored=read(E16/'folds.json')
    settings={tag:np.median([v['settings'][tag] for v in stored.values()],axis=0) for tag in TAGS}
    prior=read(E17/'controls.json')
    digital,sustain=defaultdict(Counter),{}
    patterns=[]
    by_effect=defaultdict(lambda:defaultdict(Counter))
    waveform=0.
    for f in fixtures('test'):
        case=prior['fixtures'].get(f.name)
        tick=time.perf_counter()
        row=measured(f.x,f.sr)
        waveform+=time.perf_counter()-tick
        attacks,co,scores=apply(row,models,settings)
        d=descriptors(row,co,scores['state'])
        if f.group=='sustain':
            proposals=prior['sustain'][f.name]
            sustain[f.name]=dict(E17=proposals['adaptive'],E21=gate(row,d,proposals['adaptive']))
            continue
        p=case['adaptive']
        offers=[('E17',p),('E21',gate(row,d,p))]
        for name,candidates in offers:
            matched=assign(candidates,[e[0] for e in f.events],.030*f.sr)
            counts=dict(predicted=len(candidates),matched=len(matched),unmatched=len(candidates)-len(matched),
                 repeats=sum(i in matched and e[2]=='repeat' for i,e in enumerate(f.events)))
            counts['repeatReference']=sum(e[2]=='repeat' for e in f.events)
            digital[name].update(counts)
            by_effect[f.name.rsplit('-',1)[-1]][name].update(counts)
        patterns.extend(pattern_decisions(row,f))
    assert digital['E17']['repeats']==129 and digital['E17']['unmatched']==212
    crossed_results=[]
    for row,case in crossed():
        v,co,scores=apply(row,models,settings)
        before=v['state']
        now=gate(row,descriptors(row,co,scores['state']),before)
        centre=lambda s:any(abs(x-.5*row['sr'])<=.03*row['sr'] for x in s)
        crossed_results.append(dict(**case,E16=centre(before),E21=centre(now)))
    changes=[]
    for label,row in controlled_vowels():
        attacks,co,scores=apply(row,models,settings)
        d=descriptors(row,co,scores['state'])
        found=attacks['state']
        kept=gate(row,d,found)
        changes.append(dict(name=label,state=found,qualified=kept,
            center=round(.5*row['sr']),rate=row['sr']))
    passages={}
    pd=out/'traces'
    pd.mkdir(exist_ok=True)
    for key,v in prior['passages'].items():
        with np.load(R/f'runs/e10/{key}.npz') as raw,np.load(E16/'passages'/f'{key}.npz') as base:
            row=dict(x=raw['x'],p=raw['p'],t=raw['t'],sr=48000)
            d=descriptors(row,base['coherence'],base['state'])
            np.savez_compressed(pd/f'{key}.npz',samples=row['t'],**d)
            retained=gate(row,d,v['adaptive'])
            passages[key]=dict(start=v['start'],end=v['end'],frozen=v['adaptive'],
                qualified=retained,pitch=v['pitch'],alternateRenewals=v['new'],
                note='Local sample offsets. Filtering is an interpretation only; all original cues survive.')
    pattern_summary={}
    for effect in ('all',*sorted(by_effect)):
        part=[p for p in patterns if effect=='all' or p['fixture'].endswith('-'+effect)]
        pattern_summary[effect]=dict(n=len(part),static=sum(x['better'][0] for x in part),
                                     temporal=sum(x['better'][1] for x in part))
    labelled=read(E20/'controls.json')
    save(out/'continuity.json',dict(digital=digital,byEffect=by_effect,sustain=sustain,
        crossed=crossed_results,constructedEnvelopeControls=changes,passages=passages,
        similarity=dict(summary=pattern_summary,comparisons=patterns,transforms=transformed_controls(),
            naturalNo=natural_no(labelled['cases']['no']),
            qualification='Short digital identity comparisons within existing source takes. Not language recognition.'),
        acousticRepertoire=labelled['cases']))
    save(out/'continuity-cost.json',dict(seconds=time.perf_counter()-start,freshWaveformSeconds=waveform,
                                       peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Repeat controls',dict(digital),flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
