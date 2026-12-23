import sys, time, resource
from pathlib import Path
import numpy as np
import torch
from states import fit, calibrate, process, track, load_rows
from sound_inputs import save, digest, W, ORIGINAL, R, read, require


def main(out):
    require(digest(ORIGINAL/'master.json')==read(W/'lock.json')[str(ORIGINAL/'master.json')],'reference')
    rows=load_rows()
    songs=sorted({v['song'] for v in rows.values()})
    results,config,cost={}, {}, {}
    for idx,held in enumerate(songs):
        training=[r for r in rows.values() if r['song']!=held]
        validation=songs[(idx+1)%7]
        inner=[r for r in training if r['song']!=validation]
        valid=[r for r in training if r['song']==validation]
        assert len(inner)==45 and len(valid)==9
        start=time.perf_counter()
        settings=calibrate(valid,[fit(inner,p) for p in (False,True)])
        config[held]=dict(validation=validation,settings=settings)
        save(out/'folds.json',config)
        mid=time.perf_counter()
        models=[fit(training,p) for p in (False,True)]
        modelpath=out/f'fold{idx}.pt'
        torch.save([(m.state_dict(),torch.tensor(mu),torch.tensor(sd)) for m,mu,sd in models],modelpath)
        learned=time.perf_counter()
        elapsed=0.
        for k,r in rows.items():
            if r['song']!=held:
                continue
            tick=time.perf_counter()
            c,s=process(r,models)
            results[k]=track(r,s,settings,r['quota'])
            elapsed+=time.perf_counter()-tick
            np.savez_compressed(out/f'{k}.npz',samples=r['t'],coherence=c,**s)
        cost[held]=dict(calibration=mid-start,training=learned-mid,inference=elapsed,
                       bytes=modelpath.stat().st_size,
                       parameters=[sum(p.numel() for p in m.parameters()) for m,_,_ in models])
        print(held,round(learned-start,2),settings['state'],flush=True)
    save(out/'predictions.json',results)
    save(out/'cost.json',dict(folds=cost,rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__=='__main__':
    main(Path(sys.argv[1]))
