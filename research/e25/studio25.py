"""Check the signed E25 service, protected E24 evidence and native rendering."""
import hashlib
import json
from pathlib import Path
import shutil
import time

import numpy as np

from bench25 import BASE, E23, OUT, digest, native_frame, native_video, read, save, settings

from contextlib import contextmanager
import os
import subprocess
import sys
import tempfile
from urllib.request import Request, urlopen


class Studio:
    def __init__(self,path):
        ready=read(path)
        self.url,self.token=ready["url"],ready["token"]

    def call(self,path,data=None):
        request=Request(f"{self.url}/api/{path}",data=None if data is None else json.dumps(data).encode(),
                        headers={"Content-Type":"application/json","X-Protoke-Token":self.token})
        with urlopen(request,timeout=120) as response:
            return json.load(response)

    def done(self,jid):
        stages=[]
        end=time.monotonic()+180
        while time.monotonic()<end:
            row=self.call(f"status/{jid}")
            if not stages or stages[-1]!=row["stage"]:
                stages.append(row["stage"])
            if row["status"]!="running":
                return row,stages
            time.sleep(.075)
        raise TimeoutError("The Studio fixture did not finish.")


@contextmanager
def service(root):
    app=BASE/"macos/dist/Protoke.app/Contents"
    cli=app/"MacOS"
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        ready=Path(tmp)/"ready"
        env={**os.environ,"PROTOKE_E23_CLI":str(cli/"protokepilot"),
             "PROTOKE_E23_CACHE":str(root/"empty-e22"),"PROTOKE_RENDER_CLI":str(cli/"protokerender"),
             "PROTOKE_PHONETIC_CLI":str(cli/"protokealign"),"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1"}
        with (root/"service.log").open("wb") as log:
            proc=subprocess.Popen([sys.executable,"-B",str(app/"Resources/Backend/app.py"),"--native-service",str(ready)],
                  env=env,stdin=subprocess.PIPE,stdout=log,stderr=log)
            try:
                until=time.monotonic()+15
                while not ready.is_file() and proc.poll() is None and time.monotonic()<until:
                    time.sleep(.05)
                yield Studio(ready)
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=12)
                except subprocess.TimeoutExpired:
                    proc.terminate()
                    proc.wait(timeout=5)


def clock(track):
    return [(w["text"],w["start"],w["end"],w.get("manual"),w.get("timing_reliable")) for w in track["words"]]


def native_asset(v):
    layers=[l["asset"] for l in v["layers"] if l["kind"]=="visor"]
    assert len(layers)==1 and layers[0].endswith(".visor.json"),layers
    return Path(layers[0])


def exercise(root):
    root.mkdir(exist_ok=True)
    inputs=root/"inputs"
    inputs.mkdir(exist_ok=True)
    for name in ("Pilot performance.wav","Pilot performance (Vocals).wav","Pilot performance.png","Pilot performance.words.json"):
        shutil.copyfile(E23/"studio-fixture"/name,inputs/name)
    audio=inputs/"Pilot performance.wav"
    words=audio.with_suffix(".words.json")
    immutable={str(p):digest(p) for p in (audio,words,inputs/"Pilot performance (Vocals).wav")}
    item=dict(audio=str(audio),vocals=str(inputs/"Pilot performance (Vocals).wav"),cover=str(audio.with_suffix(".png")),face=True)
    output=inputs/"Pilot performance.mp4"

    def prepare(api,item,enabled=True):
        payload=dict(tracks=[item],interruptible=True,recognise=True,automationPreset="off",director=False,
                     waveform="off",reuseJson=True,format="landscape",experimentalAcousticPilot=enabled,face=True,
                     **settings())
        jid=api.call("studio/prepare",payload)["jobId"]
        row,stages=api.done(jid)
        assert row["status"]=="review",row
        return jid,api.call(f"studio/{jid}/0/track"),stages

    def preview(api,jid,position,**extra):
        value=api.call("studio/gpu-preview",dict(jobId=jid,track=0,position=position,renderer="native",**extra))
        return value["composition"]

    def recipe(api,jid,filename,at,**patch):
        composition=preview(api,jid,at,**patch)
        asset=native_asset(composition)
        # Preview cleanup releases the superseded workspace. Keep only the
        # files required by this private verification fixture.
        copy=root/(filename+".assets")
        copy.mkdir(exist_ok=True)
        for i,layer in enumerate(composition["layers"]):
            if "asset" in layer:
                source=Path(layer["asset"])
                dst=copy/(str(i)+"-"+source.name)
                shutil.copyfile(source,dst)
                layer["asset"]=str(dst)
        output=root/(filename+".json")
        save(output,composition)
        return output,digest(asset)

    results={}
    with service(root) as api:
        jid,off,stages=prepare(api,item,False)
        assert off.get("acousticPilot") is None
        api.call("studio/discard",dict(jobId=jid))
        jid,track,stages=prepare(api,item)
        assert clock(track)==clock(off)
        assert track["acousticPilot"]["protectedProjection"] and track["acousticPilot"]["freshOwnership"]
        results["pilot"]=track["acousticPilot"]
        results["stages"]=stages
        begin=time.perf_counter()
        first,d0=recipe(api,jid,"preview-seed-1729",2.5)
        results["coldPreviewSeconds"]=time.perf_counter()-begin
        begin=time.perf_counter()
        _,warm=recipe(api,jid,"preview-warm",2.5)
        results["warmPreviewSeconds"]=time.perf_counter()-begin
        assert warm==d0
        begin=time.perf_counter()
        second,d1=recipe(api,jid,"preview-seed-4111",2.5,visorSeed=4111)
        results["liveRegenerationSeconds"]=time.perf_counter()-begin
        assert d0!=d1 and clock(api.call(f"studio/{jid}/0/track"))==clock(track)

        n=60
        a=native_frame(second,n)
        native_frame(second,210)
        b=native_frame(second,n)
        assert a.tobytes()==b.tobytes()
        results["repeatSeekSHA256"]=hashlib.sha256(a.tobytes()).hexdigest()

        project=api.call("studio/project-save",dict(jobId=jid,track=0,destination=str(root/"reopened"),referenceMedia=True))
        reopened,other,_=prepare(api,dict(project=project["manifest"],audio=item["audio"]))
        assert clock(other)==clock(track)
        assert other["settings"]["visorSeed"]==4111
        _,again=recipe(api,reopened,"preview-reopened",1.)
        assert again==d1
        results["reopenedSameAsset"]=True
        results["storedVisorSettings"]={k:track["settings"][k] for k in ("faceVisor","visorPerformance")}
        api.call("studio/discard",dict(jobId=reopened))

        # Verify output policy during a cancelled hardware export and successful restart.
        command=dict(jobId=jid,track=0,renderer="native",outputs={"0":"replace"})
        api.call("studio/render",command)
        api.call("studio/cancel",dict(jobId=jid))
        stopped,_=api.done(jid)
        assert stopped["status"]=="cancelled" and not output.exists(),stopped
        api.call("studio/render",command)
        status,stages=api.done(jid)
        assert status["status"]=="done" and output.exists(),status
        results["cancelThenExport"]=dict(cancelled=True,output=str(output),stages=stages)
    assert immutable=={p:digest(p) for p in immutable}
    assert not (root/"empty-e22").exists()
    results["inputsUnchanged"]=True

    comp=read(second)
    parity={}
    for fps in (30,60):
        dest=root/f"parity-{fps}.json"
        test=dict(comp,width=960,height=540,frameRate=dict(numerator=fps,denominator=1))
        save(dest,test)
        video=root/f"parity-{fps}.mp4"
        bench=native_video(dest,video,audio)
        checks=[]
        for t in (1,2.4,6.45):
            i=round(t*fps)
            width,height=test["width"],test["height"]
            raw=subprocess.check_output(["ffmpeg","-v","error","-i",str(video),"-vf",f"select=eq(n\\,{i})",
                                         "-frames:v","1","-pix_fmt","rgb24","-f","rawvideo","-"])
            exported=np.frombuffer(raw,dtype=np.uint8).reshape((height,width,3))
            preview=np.array(native_frame(dest,i))[:,:,:3]
            error=float(np.abs(preview.astype("f")-exported).mean())
            assert error<12
            checks.append(dict(frame=i,meanRGBError=error))
        parity[fps]=dict(bench,previewExport=checks)
    results["parity"]=parity
    save(root/"studio.json",results)


if __name__=="__main__":
    exercise(OUT/(sys.argv[1] if len(sys.argv)>1 else "studio"))
