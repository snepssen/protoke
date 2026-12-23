"""Small E9 control replay using cached E13 control peaks and the E14 interval scorer."""
from collections import Counter
import resource
import sys
import time
from pathlib import Path
import numpy as np
from followup import branch
from acoustic import Clip, train_pairs, intervals
from continuity import direct,det,Model,measure
from edges import adaptive
from samples import fixtures
from scoring import detect
from sound_inputs import W,ORIGINAL,read,save
from sound_score import assign
from sound_learn import link
from types import SimpleNamespace


def main(out):
    started=time.perf_counter()
    cached=read(W/'acoustic.json')
    refs=read(ORIGINAL/'master.json')
    rows=[(Clip(W/(row['clip']+'.npz')),cached[row['clip']]['edges'],row['events']) for row in refs]
    pair=train_pairs(rows)
    controls={item['name']:item for item in read(W/'controls.json')}
    model=Model()
    counts={tag:Counter() for tag in ('greedy','joint','release','recover','prior','selective')}
    details={}
    scratch=out/'control-frame.npz'
    try:
        for index,f in enumerate(fixtures('test')):
            prior=controls[f.name]
            t,x,s=measure(f.x,f.sr)
            p=direct(x)
            z=model(x,p)
            a=adaptive(x,p,z)
            np.savez(scratch,t=t,x=x,p=p,z=z,a=a,s=s,sr=f.sr,frames=len(f.x))
            clip=Clip(scratch)
            dets=detect(SimpleNamespace(x=f.x,sr=f.sr),t,s,det)
            edges=dict(learned=[prior['attacks'],prior['releases']],spectral=[x.tolist() for x in dets])
            summary={}
            for tag,recover in (('greedy',0),('joint',0),('release',1),('recover',2),
                                ('prior',0),('selective',1)):
                if tag=='greedy':
                    units=list(link(edges['learned'],f.sr))
                elif tag in ('prior','selective'):
                    units=branch(clip,pair,edges,bool(recover))['units']
                else:
                    units=intervals(clip,pair,edges,recover)['units']
                start=[u['start'] for u in units]
                complete=[(u['start'],u['end']) for u in units if u['end'] is not None]
                if f.group=='sustain':
                    item=dict(interior=len(start),complete=len(complete),pitchOnly=sum(
                        clip.attributes(at)['pitchChange'] is True and
                        not clip.attributes(at)['interruption'] for at in start))
                else:
                    assigned=assign(start,[e[0] for e in f.events],.03*f.sr)
                    item=dict(repeatRef=sum(e[2]=='repeat' for e in f.events),
                              repeatHit=sum(f.events[j][2]=='repeat' for j in assigned),
                              extraAttacks=len(start)-len(assigned),
                              paired=len(assign(complete,[(e[0],e[1]) for e in f.events],.03*f.sr)))
                summary[tag]=item
                counts[tag].update(item)
            details[f.name]=dict(group=f.group,results=summary)
    finally:
        scratch.unlink(missing_ok=True)
    save(out/'controls.json',dict(totals=counts,fixtures=details,
         extraSeconds=time.perf_counter()-started,peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
         crossedPitchAndGap=read(W/'factorial.json')))


if __name__=='__main__':
    main(Path(sys.argv[1]))
