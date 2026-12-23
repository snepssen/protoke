"""Private integration fixture for the bundled Mac service and Metal renderer."""
from __future__ import annotations

from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
from urllib.request import Request, urlopen

import numpy as np
from PIL import Image
import soundfile as sf
from sound_inputs import R, digest, read, save

APP=Path(__file__).resolve().parents[2]/'macos/dist/Protoke.app'
CLIS=APP/'Contents/MacOS'


def fixture(out):
    root=out/'studio-fixture'
    root.mkdir(exist_ok=True)
    words=read(out/'reference-words.json')['02']
    group=read(out/'strict-projection.json')['clips']['02']
    snapshot=read(out/group['snapshot'])
    target=next(w for w in snapshot['words'] if 195 <= w['startSample']/48000 <= 211
                and len(w['presentation'].get('adaptive',[]))>=3)
    origin=target['startSample']-2*48000
    limit=origin+7*48000
    source=next(s['master']['path'] for s in read(R/'corpora/suno-sources.json')['songs']
                if s['song']=='O Come, Save Me')
    audio=root/'Pilot performance.wav'
    voice=root/'Pilot performance (Vocals).wav'
    cover=root/'Pilot performance.png'
    for ref, dst in [(source,audio),(R/'derived/registered/O Come, Save Me/lead.wav',voice)]:
        data,rate=sf.read(ref,start=origin,frames=limit-origin,dtype='float32')
        assert rate==48000
        sf.write(dst,data,rate,subtype='PCM_24')
    Image.new('RGB',(960,540),(23,33,38)).save(cover)
    selected=[]
    for w in words:
        a,b=round(w['start']*48000),round(w['end']*48000)
        if origin<=a<b<=limit:
            selected.append(dict(text=w['text'],start=(a-origin)/48000,end=(b-origin)/48000))
    save(audio.with_suffix('.words.json'),selected)
    identity=digest(audio)
    mapped=[]
    for w in snapshot['words']:
        if origin<=w['startSample']<w['endSample']<=limit:
            mapped.append(dict(w,startSample=w['startSample']-origin,endSample=w['endSample']-origin,
                presentation={m:[dict(p,startSample=p['startSample']-origin,endSample=p['endSample']-origin)
                    for p in v] for m,v in w['presentation'].items()}))
    folder=out/'pilot-cache/acoustic-pilot-v1/projection'
    folder.mkdir(parents=True,exist_ok=True)
    save(folder/(identity+'.json'),dict(snapshot,audioSHA256=identity,masterSamples=limit-origin,words=mapped,
         sourceAssetSHA256=digest(Path(source)),sourceOrigin=origin,fixture=True))
    return dict(audio=str(audio),vocals=str(voice),cover=str(cover)),target['text']


class Studio:
    def __init__(self, path):
        data=read(path)
        self.url=data['url']
        self.token=data['token']

    def call(self,path,data=None):
        target=f'{self.url}/api/{path}'
        request=Request(target, data=json.dumps(data).encode() if data is not None else None,
                        headers={'Content-Type':'application/json','X-Protoke-Token':self.token})
        with urlopen(request,timeout=35) as res:
            return json.load(res)

    def done(self,jid):
        start=time.perf_counter()
        stages=[]
        while time.perf_counter()-start<160:
            value=self.call(f'status/{jid}')
            if not stages or stages[-1]!=value['stage']:
                stages.append(value['stage'])
            if value['status']!='running':
                return value,stages
            time.sleep(.075)
        raise TimeoutError('Studio job exceeded the fixture budget.')


@contextmanager
def app_service(out):
    import tempfile
    with tempfile.TemporaryDirectory(prefix='e23-service-',dir=out) as d:
        path=Path(d)/'service.ready'
        env={**os.environ,'PROTOKE_E23_CLI':str(CLIS/'protokepilot'),
            'PROTOKE_E23_CACHE':str(out/'pilot-cache'),
            'PROTOKE_E23_WEIGHTS':str(out/'private-weights.json'),
            'PROTOKE_RENDER_CLI':str(CLIS/'protokerender'),
            'PROTOKE_PHONETIC_CLI':str(CLIS/'protokealign')}
        for flag in ('HF_HUB_OFFLINE','TRANSFORMERS_OFFLINE'):
            env[flag]='1'
        backend=APP/'Contents/Resources/Backend/app.py'
        with (out/'studio-service.log').open('wb') as log:
            proc=subprocess.Popen([sys.executable,'-B',str(backend),'--native-service',str(path)],
                 stdin=subprocess.PIPE,stdout=log,stderr=log,env=env)
            try:
                begin=time.perf_counter()
                while not path.is_file() and proc.poll() is None and time.perf_counter()-begin<15:
                    time.sleep(.05)
                yield Studio(path)
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=12)
                except subprocess.TimeoutExpired:
                    proc.terminate()
                    proc.wait(timeout=5)


def render_comparison(out,comp,audio,target):
    root=out/'render-comparison'
    root.mkdir(exist_ok=True)
    ffmpeg=shutil.which('ffmpeg')
    ffprobe=shutil.which('ffprobe')
    render=CLIS/'protokerender'
    choices=[c for c in comp.get('cues',[]) if c['text']==target]
    assert len(choices)>=2
    selected=choices[1]
    result={}
    for fps in (30,60):
        plan=dict(comp,width=640,height=360,frameRate=dict(numerator=fps,denominator=1))
        recipe=root/f'{fps}.json'
        save(recipe,plan)
        raw_mp4=root/f'{fps}-native-video.mp4'
        final=root/f'{fps}-native.mp4'
        metrics=root/f'{fps}-cost.json'
        t=time.perf_counter()
        subprocess.run([render,recipe,'--output',raw_mp4,'--metrics',metrics],
                       check=True,stdout=subprocess.DEVNULL)
        secs=time.perf_counter()-t
        subprocess.run([ffmpeg,'-y','-v','error','-i',raw_mp4,'-i',audio,'-map','0:v:0','-map','1:a:0',
                        '-c:v','copy','-c:a','aac','-shortest',final],check=True)
        ff=json.loads(subprocess.check_output([ffprobe,'-v','error','-show_streams','-of','json',final]))
        streams={s['codec_type']:s for s in ff['streams']}
        index=math.ceil(selected['start']*fps/1_000_000)
        frames={}
        snapshots={}
        for i in (index-1,index,index+1):
            raw=subprocess.check_output([render,recipe,'--output','-','--frame',str(i)])
            preview=np.frombuffer(raw,'uint8').reshape((360,640,4))[:,:,[2,1,0]]
            decoded=subprocess.check_output([ffmpeg,'-v','error','-i',final,'-vf',f'select=eq(n\\,{i})',
                    '-frames:v','1','-pix_fmt','rgb24','-f','rawvideo','-'])
            export=np.frombuffer(decoded,'uint8').reshape((360,640,3))
            snapshots[i]=preview
            frames[i]=dict(rasterMAE=float(np.abs(preview.astype('f')-export.astype('f')).mean()),
                            clockUs=i*1_000_000//fps)
            if i==index:
                Image.fromarray(preview).save(root/f'{fps}-preview.png')
                Image.fromarray(export).save(root/f'{fps}-decoded.png')
                frames[i]['MAEToPreviousCue']=float(np.abs(snapshots[i-1].astype('f')-export.astype('f')).mean())
        difference=np.max(np.abs(snapshots[index].astype('f')-snapshots[index-1].astype('f')),axis=2) > 20
        assert difference.any()
        for i in (index-1,index):
            decoded=subprocess.check_output([ffmpeg,'-v','error','-i',final,'-vf',f'select=eq(n\\,{i})',
                '-frames:v','1','-pix_fmt','rgb24','-f','rawvideo','-'])
            exported=np.frombuffer(decoded,'uint8').reshape((360,640,3))[difference].astype('f')
            scores={k:float(np.mean(np.abs(snapshots[k][difference].astype('f')-exported))) for k in (index-1,index)}
            frames[i]['changedPixels']=int(difference.sum())
            frames[i]['cueClassificationMAE']=scores
            assert min(scores,key=scores.get)==i
        result[fps]=dict(encodingSeconds=secs,file=str(final.relative_to(out)),cue=selected,
            quantisationMs=(index*1_000_000/fps-selected['start'])/1000,frames=frames,
            displayedFrameCount=int(streams['video']['nb_frames']),expectedFrameCount=math.ceil(plan['duration']*fps/1e6),
            audioVideoEndDeltaMs=1000*(float(streams['audio']['duration'])-float(streams['video']['duration'])),
            native=read(metrics))
        print(fps,'fps preview/export cue agreement',frames[index]['cueClassificationMAE'],flush=True)
    return result


def whole_pipeline(out):
    item,target=fixture(out)
    results={}
    with app_service(out) as app:
        values=app.call('defaults')
        assert values['acousticPilotAvailable']
        options=dict(tracks=[item],interruptible=True,recognise=True,
            automationPreset='off',director=False,waveform='off',reuseJson=True,format='landscape')
        def prepare(enabled,tracks=None):
            data=dict(options,experimentalAcousticPilot=enabled,tracks=tracks or [item])
            start=time.perf_counter()
            jid=app.call('studio/prepare',data)['jobId']
            row,stages=app.done(jid)
            if row['status']!='review':
                raise RuntimeError(f"Prepare failed: {row.get('errors')}")
            return jid,app.call(f'studio/{jid}/0/track'),dict(stages=stages,seconds=time.perf_counter()-start)
        def clock(row):
            return [(w['text'],w['start'],w['end'],bool(w.get('manual'))) for w in row['words']]
        jid,ordinary,state=prepare(False)
        assert not ordinary.get('acousticPilot')
        results['stable']=state | {'words':len(ordinary['words'])}
        app.call('studio/discard',{'jobId':jid})
        jid,track,state=prepare(True)
        assert clock(track)==clock(ordinary), (clock(track),clock(ordinary))
        assert track['acousticPilot']['status']=='ready' and track['acousticPilot']['protectedProjection']
        results['optIn']=state|{'observations':track['acousticPilot']['observations'],
            'words':len(track['words']),'timelineIdentical':True}
        for mode in ('word','syllable','sound','adaptive'):
            v=app.call('studio/pilot-presentation',dict(jobId=jid,track=0,mode=mode))
            assert clock(v)==clock(track)
            results.setdefault('display',{})[mode]=sum(len(w.get('karaokeUnits',[]))>1 for w in v['words'])
        assert results['display']['adaptive']>0 and results['display']['word']==0
        print('Frozen recognition clocks and four pilot display modes',results['display'],flush=True)
        v=app.call('studio/gpu-preview',dict(jobId=jid,track=0,position=2,renderer='metal'))
        comp=v['composition']
        assert any(c['offset'] for c in comp['cues'] if c['text']==target)
        results['previewCueTotal']=len(comp['cues'])
        results['render']=render_comparison(out,comp,Path(item['audio']),target)
        dest=out/'studio-reopened'
        project=app.call('studio/project-save',dict(jobId=jid,track=0,destination=str(dest),referenceMedia=True))
        reopened,other,state=prepare(True,[dict(project=project['manifest'],audio=item['audio'])])
        assert clock(other)==clock(track) and other['acousticPilot']['cached']
        assert [w.get('karaokeUnits') for w in other['words']]==[w.get('karaokeUnits') for w in v.get('words',track['words'])]
        results['reopen']=state | dict(timelineIdentical=True,nativeCacheHit=True)
        app.call('studio/discard',{'jobId':reopened})
        response=app.call('studio/render',dict(jobId=jid,track=0,renderer='metal',outputs={'0':'replace'}))
        status,stages=app.done(response['jobId'])
        assert status['status']=='done', status.get('errors')
        results['studioExport']=dict(stages=stages,results=status['results'])
        results['targetWord']=target
        save(out/'studio-benchmark.json',results)
        print('Prepared, reopened and exported via the bundled Studio service.',flush=True)


if __name__=='__main__':
    out=Path(sys.argv[1])
    if '--fixture-only' in sys.argv:
        fixture(out)
    else:
        whole_pipeline(out)
