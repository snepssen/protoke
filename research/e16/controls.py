"""Transfer diagnostics only. No test fixture or passage selects a parameter."""
from collections import Counter,defaultdict
from itertools import product
from pathlib import Path
import sys,time
import numpy as np
from scipy.signal import find_peaks
from states import load_rows,fit,process,cuts,decode,make_row,shift
from attributes import detector,exemplars,activate,choose,centre,describe
from sound_inputs import W,R,read,save
from sound_score import assign
from samples import fixtures,corpus,VOWELS,FRIC,read as audio
from continuity import measure,direct,C

TAGS=('state','pitchInput','hybrid')


def measured(y,sr):
    t,x,_=measure(y.astype('f'),sr)
    return make_row(dict(t=t,x=x,p=direct(x),sr=sr,frames=len(y)))


def crossed():
    # Match the E13 factorial waveform exactly.
    for sr,f0,step,gap in product((44100,48000),(155,235,320),(-4,0,4),(False,True)):
        sec=np.arange(sr)/sr-.5
        freq=f0*2**(step*np.clip((sec+.012)/.024,0,1)/12)
        phase=np.cumsum(2*np.pi*freq/sr)
        y=.2*sum(np.sin(phase*h)/h for h in range(1,9))
        if gap:
            y*=np.clip((abs(sec)-.006)/.009,0,1)
        yield measured(y,sr),dict(rate=sr,f0=f0,step=step,gap=gap)


def apply(row,models,settings):
    coherence,scores=process(row,models)
    attacks={}
    for tag in TAGS:
        spacing,threshold=settings[tag]
        peaks=cuts(row,scores[tag],spacing)
        ids=peaks[scores[tag][peaks]>=threshold]
        attacks[tag]=decode(row,scores[tag],ids,tag=='hybrid')['edges'][0]
    return attacks,coherence,scores


def independent_pitch(row):
    x=row['x']
    f=x[:,-3]
    ok=(x[:,-4]>.5)&(f>0)
    return np.where(shift(ok,-12)&shift(ok,12),
        12*np.log2(shift(f,12).clip(.01)/shift(f,-12).clip(.01)),0)


def transfer(models):
    result=defaultdict(list)
    def score(key,y,sr,events):
        r=measured(y,sr)
        p=activate(models,r)
        for a,b,name in events:
            if a<0 or b>len(y) or b<=a or not name:
                continue
            result[key].append((name,choose(p[centre(r,a,b)].mean(0),0)))
    mapping={p:'vowel' for p in VOWELS}
    mapping.update({p:'noise' for p in FRIC},m='nasal',n='nasal',ng='nasal')
    mapping.update({p:'closure' for p in 'p t k b d g'.split()})
    for f in corpus('test'):
        if int(f.name.split(':')[-1])<10:
            score('NUS-'+f.group,f.x,f.sr,[(a,b,mapping.get(p)) for a,b,p in f.events])
    probe=R/'runs/e9/takes/probe'
    audio_data,sr=audio(probe.with_suffix('.wav'))
    ipa={p:g for group,g in [('mnŋ','nasal'),('ptkbdɡ','closure'),('ʃθfsʒz','noise'),
                             ('ɑɪiʊuɔəoɛæ','vowel')] for p in group}
    score('VoiceForge-token',audio_data,sr,[(t['start'],t['end'],ipa.get(t['ipa']))
        for t in read(probe.with_suffix('.json'))['tokens']])
    return {k:describe(v) for k,v in result.items()}


def main(out):
    rows=load_rows()
    calibration=read(out/'folds.json')
    settings={tag:np.median([v['settings'][tag] for v in calibration.values()],axis=0)
              for tag in TAGS}
    models=[fit(list(rows.values()),p) for p in (False,True)]
    attr=detector(list(exemplars(rows)))
    results=dict(settings=settings,transfer=transfer(attr))
    trials=[]
    for r,case in crossed():
        attacks,_,scores=apply(r,models,settings)
        i=np.abs(r['t']-.5*r['sr'])<=.03*r['sr']
        trials.append(dict(**case,pitch=float(np.max(abs(independent_pitch(r)[i]))),
            **{tag:any(abs(a-.5*r['sr'])<=.03*r['sr'] for a in v) for tag,v in attacks.items()}))
    results['crossed']=trials
    digital=defaultdict(Counter)
    sustain={}
    old={q['name']:q for q in read(W/'controls.json')}
    for f in fixtures('test'):
        r=measured(f.x,f.sr)
        attacks,_,scores=apply(r,models,settings)
        fine=cuts(r,scores["state"],24)
        attacks["state24"]=r["t"][fine[scores["state"][fine]>=settings["state"][1]]].tolist()
        attacks['E13']=old[f.name]['attacks']
        if f.group=='sustain':
            sustain[f.name]=attacks
        else:
            assert old[f.name]['events']==[list(e) for e in f.events]
            for tag,v in attacks.items():
                linked=assign(v,[e[0] for e in f.events],.03*f.sr)
                digital[tag].update(n=len(v),matched=len(linked),repeat=sum(
                    i in linked and e[2]=='repeat' for i,e in enumerate(f.events)))
    results.update(digital=digital,sustain=sustain)
    (out/'passages').mkdir()
    passages={}
    for key,(_,start,end) in dict(C['cases'],eeps=['poor',40,49],objections=['poor',196,205],
                                  lab=['lab',0,14]).items():
        with np.load(R/f'runs/e10/{key}.npz') as source:
            v={n:source[n] for n in ('x','p','t')}
        tick=time.perf_counter()
        r=make_row(dict(v,sr=48000,frames=round((end-start)*48000)))
        attacks,c,s=apply(r,models,settings)
        duration=time.perf_counter()-tick
        p=activate(attr,r)
        pitch=independent_pitch(r)
        transitions=find_peaks(abs(pitch),height=1,distance=32)[0]
        np.savez_compressed(out/'passages'/f'{key}.npz',samples=r['t'],coherence=c,attributes=p,
                            semitones=pitch,**s)
        passages[key]=dict(start=start,end=end,pitchSamples=r['t'][transitions],attacks=attacks,
                           secondPassSeconds=duration)
    results['passages']=passages
    save(out/'controls.json',results)


if __name__=='__main__':
    main(Path(sys.argv[1]))
