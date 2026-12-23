"""Reproduce E14 from the frozen E13 acoustic and ASR caches."""
import os
import resource
import sys
import time
import shutil
from pathlib import Path
from sound_inputs import W, ORIGINAL, read, save, digest, require
from sound_learn import anchor, link
from acoustic import Clip, train_pairs, intervals, train_class, classify


def timed_run(out):
    started=time.perf_counter()
    refs={row['clip']:row for row in read(ORIGINAL/'master.json')}
    cached=read(W/'acoustic.json')
    ref_hash=read(W/'lock.json')[str(ORIGINAL/'master.json')]
    require(digest(ORIGINAL/'master.json')==ref_hash,'reference digest')
    clips={k:Clip(W/(k+'.npz')) for k in refs}
    names=sorted({r['song'] for r in refs.values()})
    require(len(names)==7 and sum(len(r['events']) for r in refs.values())==563,'dataset')
    variants={}
    oracle={}
    times={}
    for song in names:
        train=[(clips[k],cached[k]['edges'],r['events']) for k,r in refs.items() if r['song']!=song]
        test=[k for k,r in refs.items() if r['song']==song]
        require(len(train)==54 and len(test)==9,'fold membership')
        tick=time.perf_counter()
        ranker=train_pairs(train)
        scorer=train_class(train)
        trained=time.perf_counter()
        for k in test:
            clip=clips[k]
            row=cached[k]
            d=row['edges']
            output={'greedy':dict(units=row['units'],
                                  openReleases=sorted(set(d['learned'][1])-{u['end'] for u in row['units']}))}
            for name,recover,local in (('local',0,True),('joint',0,False),
                                       ('release',1,False),('recover',2,False)):
                branch=intervals(clip,ranker,d,recover,local)
                for unit in branch['units']:
                    start=unit['start']
                    unit['id']=f"{k}.{start}"
                    unit['motion']=clip.attributes(start)
                    unit['identity']='unassigned'
                    unit['extended']=unit['end'] is not None and (unit['end']-start)/clip.rate >= .35
                complete=[u for u in branch['units'] if u['end'] is not None]
                spans=[(u['start'],u['end']) for u in complete]
                for unit,sound in zip(complete,classify(clip,spans,scorer),strict=True):
                    unit['sound']=sound
                output[name]=branch
            variants[k]=dict(rate=clip.rate,frames=clip.frames,track=row['lane'],
                             source='unknown',offset=refs[k]['offset'],unknown='unlabelled',
                             branches=output)
            # Held-out labels enter this diagnostic only, after prediction.
            oracle[k]=classify(clip,[(e['start'],e['end']) for e in refs[k]['events']],scorer)
        times[song]=dict(trainSeconds=trained-tick,clipSeconds=time.perf_counter()-trained)
        print('held out',song,flush=True)
    save(out/'candidate-layer.json',variants)
    save(out/'conditional.json',oracle)
    save(out/'provenance.json',dict(reference=ref_hash,e13=digest(W/'primary.sha256'),
         code={p.name:digest(p) for p in sorted(Path.cwd().glob('*.py'))},
         protocol=digest(Path('PROTOCOL.md'))))
    for src,dst in [('scores.json','baseline.json'),('primary.sha256','baseline.sha256'),
                    ('research-commit.txt','baseline-commit.txt')]:
        shutil.copyfile(W/src,out/dst)
    acoustic_seconds=time.perf_counter()-started
    from evaluate import evaluate
    from lexical import evaluate_language
    evaluate(out,refs,variants,cached,oracle)
    evaluate_language(out,refs,variants)
    save(out/'cost.json',dict(acousticSeconds=acoustic_seconds,totalSeconds=time.perf_counter()-started,
         inferenceSeconds=sum(t['clipSeconds'] for t in times.values()),folds=times,
         peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
         fileBytes={p.name:p.stat().st_size for p in out.iterdir() if p.is_file()}))


if __name__=='__main__':
    os.umask(0o077)
    timed_run(Path(sys.argv[1]))
