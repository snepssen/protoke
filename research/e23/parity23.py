"""Private reference generation and native feature/model comparison."""
import os
from pathlib import Path
import subprocess
import sys
import time

import numpy as np
import soundfile as sf
from sound_inputs import R, digest, read, save

os.environ['E10_DIR']=str(R/'runs/e10')
from continuity import BASE, Model, context, direct
from features import measure, peaks, spectrum
from stemforge_worker.analysis import pitch_track

BIN=R/'runs/e23-build/release/protokepilot'


def private_weights(out):
    path=out/'private-weights.json'
    import torch

    sources=[BASE/'direct.pt',R/'runs/e10/continuity.pt']
    tensors=[torch.load(p,weights_only=True,map_location='cpu') for p in sources]
    def network(data,dilations):
        layers=[]
        for i,dilation in zip(range(0,len(dilations)*2,2),dilations):
            w=data['state'][f'{i}.weight'].numpy()
            b=data['state'][f'{i}.bias'].numpy()
            layers.append(dict(input=w.shape[1],output=w.shape[0],dilation=dilation,
                         taps=w.transpose(2,1,0).reshape(w.shape[2],-1),bias=b))
        return dict(mean=data['mu'].numpy(),scale=data['sd'].numpy(),layers=layers)
    identity='/'.join(digest(p) for p in sources)
    save(path,dict(schema='protoke.e23.private-research-tensors/1',identity=identity,
                   threshold=float(tensors[0]['threshold']),e9=network(tensors[0],[1,2,4,8,1,1]),
                   e10=network(tensors[1],[1,3,9,16,1,1])))
    return path


def sources(out):
    root=out/'vectors'
    root.mkdir(exist_ok=True)
    made=[]
    for label,rate,secs in [('silence',48000,.07),('quiet',44100,.34),('impulses',48000,.24),
                            ('stereo',44100,.85),('sustained',48000,1.65),('glide',44100,1.15),
                            ('short',48000,.015)]:
        t=np.arange(max(1,round(secs*rate)))/rate
        x=np.zeros(len(t))
        if label=='quiet':
            x=2e-6*np.sin(2*np.pi*197*t)
        if label=='impulses':
            x[[0,120,rate//10,len(t)-1]]=[.4,-.7,.8,-.4]
        if label=='stereo':
            x=np.c_[.21*np.sin(2*np.pi*231*t),.12*np.cos(2*np.pi*192*t)]
        if label=='sustained':
            x=.24*np.sin(2*np.pi*165*t)+.06*np.cos(2*np.pi*330*t)
        if label=='glide':
            phi=2*np.pi*(170*t+48*t*t)
            x=.26*np.sin(phi)+.05*np.cos(phi*3)
        p=root/f'{label}.wav'
        sf.write(p,x,rate,subtype='FLOAT')
        made.append((label,p))
    cases=[
        ('real-singing',R/'derived/registered/Maybe One More/lead.wav',121.4,2.1),
        ('dense-singing',R/'derived/registered/Single File/lead.wav',58.8,2.1),
        ('sustained-song',R/'derived/registered/Verdict Garbage/lead.wav',209.1,2.1),
        ('processed-chops',R/'runs/e11/chops.lead.wav',4.,2.1),
    ]
    for label,p,a,n in cases:
        rate=sf.info(p).samplerate
        audio,_=sf.read(p,start=round(a*rate),frames=round(n*rate),dtype='float32')
        v=root/f'{label}.wav'
        sf.write(v,audio,rate,subtype='FLOAT')
        made.append((label,v))
    return made


def deviation(a,b):
    if np.shape(a)!=np.shape(b):
        return dict(shape=[np.shape(a),np.shape(b)])
    x=np.abs(np.asarray(a)-np.asarray(b))
    return dict(max=float(x.max(initial=0)),median=float(np.median(x)) if x.size else 0,
                p99=float(np.percentile(x,99)) if x.size else 0,
                p999=float(np.percentile(x,99.9)) if x.size else 0)


def invoke(audio,target,weights,chunk,extra=()):
    cmd=[str(BIN),str(audio),str(target),'--weights',str(weights),'--chunk',str(chunk),*extra]
    subprocess.run(cmd,check=True)
    return read(target)


def event_delta(got,wanted):
    return dict(matched=len(got&wanted),removed=sorted(wanted-got),added=sorted(got-wanted))


def benchmark(out,weights):
    model=Model()
    cases=[]
    for label,source in sources(out):
        native=invoke(source,out/'vectors'/f'{label}.native.json',weights,64,('--diagnostic',))
        again=invoke(source,out/'vectors'/f'{label}.replay.json',weights,16_384,('--diagnostic',))
        v=native['diagnostic']
        replay=again['diagnostic']
        x,sr=sf.read(source,dtype='float32',always_2d=True)
        pcm=x.mean(1)
        t0=time.perf_counter()
        t,features,flux=measure(pcm,sr)
        p=direct(features)
        z=model(features,p)
        cost=time.perf_counter()-t0
        y=np.array(v['features'],dtype='f').reshape(-1,94)
        pitch=np.array(v['pitchPCM16k'])
        _,_,ref_pitch_pcm=pitch_track(pcm,sr)
        s_ref=features[:,-3]*500
        s_got=y[:,-3]*500
        both=(s_ref>0)&(s_got>0)
        power=[]
        for ms in (5.5,22,44):
            _,ref=spectrum(pcm,sr,ms,np.array([0,min(2*(t[1] if len(t)>1 else round(sr*.0025)),len(pcm)-1),len(pcm)-1]))
            power.extend(ref)
        native_power=v['power']
        p0=np.concatenate(power)
        p1=np.concatenate(native_power)
        reliable=p0>1e-10
        max_rel=np.abs(p0-p1)/(2e-8 + .001*np.abs(p0))
        got={(e['role'],e['sample']) for e in native['analysis']['events']}
        wanted={(role,int(t[f])) for role,found in zip(('onset','release'),
                         peaks(p[:,:2],direct.h,(t[1]-t[0])/sr if len(t)>1 else .0025)) for f in found}
        shape_cols=[w+j for w in (0,30,60) for j in [0,*range(2,30)]]
        flat_cols=[1,31,61]
        f0=deviation(s_ref[both],s_got[both])
        r=dict(case=label,rate=sr,seconds=len(pcm)/sr,frames=len(t),sourceSha256=digest(source),
               nativeSeconds=native['seconds'],pythonSeconds=cost,nativePeakRSS=native['peakRSSBytes'],
               pcm=deviation(pcm,v['sourcePCM']),pitchInput=deviation(ref_pitch_pcm,pitch),
               power=deviation(p0,p1),referencePowerBins=int(reliable.sum()),
               outOfPowerTolerance=int(((max_rel>1)&reliable).sum()),
               dbShape=deviation(features[:,shape_cols],y[:,shape_cols]),
               flatness=deviation(features[:,flat_cols],y[:,flat_cols]),
               pitchHz=f0,voicedAgreement=float(np.mean((s_ref>0)==(s_got>0))),
               flux=deviation(flux.ravel(),v['flux']),
               context=deviation(context(features).ravel(),v['context']),
               e9=deviation(p.ravel(),v['e9']),e10=deviation(z.ravel(),v['e10']),
               onsetRelease=event_delta(got,wanted),chunkFeatures=deviation(v['features'],replay['features']),
               chunkModel=deviation(v['e10'],replay['e10']),
               chunkEvents=native['analysis']['events']==again['analysis']['events'],
               chunkCoordinates=got=={(e['role'],e['sample']) for e in again['analysis']['events']})
        cases.append(r)
        print(label,'shape',r['dbShape']['p999'],'heads',r['e10']['p99'],'on/off',
              len(wanted),r['onsetRelease']['matched'],'native seconds',round(r['nativeSeconds']['total'],3),flush=True)
    save(out/'parity.json',dict(schema='e23.parity/1',vectors=cases,
        qualification='E9/E10 evidence parity only. No E16–E22 learned or publication parity inferred.'))


if __name__=='__main__':
    out=Path(sys.argv[1])
    out.mkdir(exist_ok=True)
    path=private_weights(out)
    if '--weights-only' not in sys.argv:
        benchmark(out,path)
