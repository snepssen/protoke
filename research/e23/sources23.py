"""Existing ASR/separation workflow measurements with no model downloads."""
import os
from pathlib import Path
import shutil
import sys
import time
import soundfile as sf
from sound_inputs import R, read, save
from parity23 import invoke

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))


def measurement(out):
    from separate import resolve, separated_vocal, SMOOTH
    from transcribe import transcribe
    from transcribe.mlx_parakeet import MlxParakeetEngine
    local_models=R/'cache/models'
    media=out/'studio-fixture'
    mix=media/'Pilot performance.wav'
    supplied=media/'Pilot performance (Vocals).wav'
    run=out/'source-workflows'
    run.mkdir(exist_ok=True)
    weight=out/'private-weights.json'
    summary={}
    modeldir=run/'local-models'
    modeldir.mkdir(exist_ok=True)
    for name in ('UVR-MDX-NET-Inst_HQ_3.onnx','download_checks.json','mdx_model_data.json','vr_model_data.json'):
        p=modeldir/name
        if not p.exists():
            if name.endswith('.onnx'):
                p.symlink_to(local_models/name)
            else:
                shutil.copyfile(local_models/name,p)
    try:
        engine=resolve().name
        t=time.perf_counter()
        voice,cached=separated_vocal(str(mix),str(run/'separated'),quality=SMOOTH,
                                     model_dir=str(modeldir))
        elapsed=time.perf_counter()-t
        t=time.perf_counter()
        voice2,warm=separated_vocal(str(mix),str(run/'separated'),quality=SMOOTH,
                                    model_dir=str(modeldir))
        assert voice2==voice and warm
        warm_seconds=time.perf_counter()-t
        info=sf.info(voice)
        target=sf.info(mix)
        comparable=abs(info.duration-target.duration)<=.075
        variants={}
        combinations=[('mix',mix,None),('supplied',mix,supplied),
                      ('extracted',mix if comparable else Path(voice),Path(voice) if comparable else None)]
        for label,audio,stem in combinations:
            args=('--voice',str(stem),'--lane',label) if stem else ()
            result=invoke(audio,run/f'{label}.json',weight,1024,args)
            variants[label]=dict(events=len(result['analysis']['events']),rate=result['analysis']['rate'],
                sampleCount=result['analysis']['sampleCount'],timings=result['seconds'],
                lane=result['analysis']['lane'])
        summary['separation']=dict(engine=engine,quality=SMOOTH,seconds=elapsed,cacheHit=cached,
            warmSeconds=warm_seconds,alignedDuration=comparable,
            extractedDuration=info.duration,suppliedDuration=target.duration,
            variants=variants)
    except Exception as e:
        summary['separation']=dict(status='unavailable',error=str(e))
    save(out/'source-workflows.json',summary)

    calm=R/'derived/registered/Calm Before the Boom/lead.wav'
    try:
        t=time.perf_counter()
        words=transcribe(str(calm),name=MlxParakeetEngine.name)
        summary['ASR']=dict(engine=MlxParakeetEngine.name,seconds=time.perf_counter()-t,
            audioSeconds=sf.info(calm).duration,words=len(words),source=str(calm))
        save(run/'calm-recognition.json',words)
    except Exception as e:
        summary['ASR']=dict(status='unavailable',error=str(e))
    save(out/'source-workflows.json',summary)
    print(summary,flush=True)


if __name__=='__main__':
    os.environ['HF_HUB_OFFLINE']='1'
    os.environ['TRANSFORMERS_OFFLINE']='1'
    os.environ.setdefault('HF_HUB_CACHE',str(Path.home()/'Resources'/'huggingface-hub'))
    measurement(Path(sys.argv[1]))
