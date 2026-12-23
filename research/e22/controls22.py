"""Deterministic family reconciliation and release-focused physical controls."""
from collections import Counter
import os
from pathlib import Path
import sys
import time
import numpy as np
from sound_inputs import R, read, save
os.environ['E10_DIR']=str(R/'runs/e10')
from acoustics18 import Models, analyse
from continuity import Model, direct, measure
from edges import adaptive
from fusion22 import physical_support, release_features
from groups19 import Evidence
from identity21 import report, top
from states import make_row

E21=R/'runs/e21'


def reconciliation(r):
    prior=r['prior']
    current,margin=top(prior)
    short=r['probability']['isolated']
    context=r['probability']['context']
    within=r['probability']['trajectory']
    f,_=top(short)
    t,_=top(context)
    if f=='nasal' and t=='nasal' and current=='vowel' and margin<.32 and context[t]>=.78:
        return 'nasal'
    if (f=='closure' and current in ('vowel','noise') and margin<.32 and short[f]>=.85 and
        (t=='closure' or (within.get('closure',0)>=.65 and r['physical']['pitchCoverage']<=.35))):
        return 'closure'
    return current


def family_audit():
    rows=read(E21/'identity.json')['comparisons']['breath-closure-nasal-noise-vowel']['items']
    cases=[]
    for r in rows:
        prior=top(r['prior'])[0]
        t=top(r['probability']['context'])[0]
        i=top(r['probability']['isolated'])[0]
        agree=t==i and r['probability']['context'][t]>=.78 and top(r['prior'])[1]<.32
        broad=t if agree else prior
        specific=reconciliation(r)
        cases.append(dict(clip=r['clip'],id=r['id'],song=r['song'],reference=r['family'],
                          general=prior,guardedAgreement=broad,specific=specific))
    modes=('general','guardedAgreement','specific')
    summary=lambda records:{mode:report([(r['reference'],r[mode]) for r in records]) for mode in modes}
    return dict(total=summary(cases),byRecording={s:summary([r for r in cases if r['song']==s])
                for s in sorted({r['song'] for r in cases})},cases=cases,
        qualification='E21 recording-held-out literal families. No separate silence labels in this corpus.')


def synthetic_release():
    rate=44100
    t=np.arange(rate)/rate
    step=rate//2
    rng=np.random.default_rng(2211)
    f=np.where(t<.5,180.,250.)
    tone=.18*np.sin(np.cumsum(f)*2*np.pi/rate)+.05*np.sin(np.cumsum(f)*4*np.pi/rate)
    carrier=tone.copy()
    smooth=.18*np.sin(t*2*np.pi*180)+.05*np.sin(t*4*np.pi*180)
    stop=smooth.copy()
    stop[step:]=0
    echo=stop.copy()
    shift=round(.052*rate)
    echo[shift:]+=.48*stop[:-shift]
    next_sound=smooth.copy()
    next_sound[step:]=.11*np.sin(t[step:]*2*np.pi*310)+.10*np.sin(t[step:]*6*np.pi*310)
    fric=.045*rng.normal(size=len(t))
    fric[step:]=0
    taper=smooth*np.where(t<.5,1.,np.exp(-(t-.5)*24))
    equal=.66*smooth+.01*rng.normal(size=len(t))
    fixtures=[
        ('dry-vowel-stop','vowel',True,stop),('vowel-stop-with-echo','vowel',True,echo),
        ('voiced-shape-transition','vowel',True,next_sound),('fricative-termination','noise',True,fric),
        ('long-vowel-taper','vowel',True,taper),('pitch-only-step','vowel',False,carrier),
        ('continuous-noisy-vowel','vowel',False,equal),('digital-silence','closure',False,np.zeros(len(t))),
    ]
    engine,continuity=Models(),Model()
    cases=[]
    for name,family,expected,audio in fixtures:
        samples,x,_=measure(audio.astype('f'),rate)
        p=direct(x)
        z=continuity(x,p)
        row=make_row(dict(x=x,t=samples,p=p,z=z,a=adaptive(x,p,z),sr=rate,frames=len(audio)))
        _,tr=analyse(row,engine)
        ev=Evidence(samples,x,p,tr['coherence'],tr['curves'],tr['scores'],tr['restart'])
        d=release_features(ev,step,rate)
        cases.append(dict(case=name,expectedAtReference=expected,reference=step,rate=rate,
                family=family,physical=d,corroborated=physical_support(d,family,'release'),
                direct=d['directRelease']>=.38))
    return cases


def main(out):
    start=time.perf_counter()
    c=read(E21/'continuity.json')
    e20=read(R/'runs/e20/controls.json')
    save(out/'acoustic-controls.json',dict(family=family_audit(),releaseFixtures=synthetic_release(),
        continuity=dict(trajectories=dict(location='e21/traces',schema='E21 independent grid',
                                          continuation='clock-preserving reference'),
            digital=c['digital'],sustains=c['sustain'],crossed=c['crossed'],
            passages=c['passages'],originalReal=e20['realSustain'],
            constructedEnvelopeControls=c['constructedEnvelopeControls'],repertoire=c['acousticRepertoire'],
            birthdays=e20['birthdays'],
            note='E22 tests a publication policy. These frozen detector traces and counts are inherited.')))
    save(out/'controls-cost.json',dict(seconds=time.perf_counter()-start))


if __name__=='__main__':
    main(Path(sys.argv[1]))
