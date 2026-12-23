"""Verify the locally signed app service with real, copied Studio inputs."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import time

import numpy as np

from bench27 import BASE, COVER, RUN, digest, read, save, native_frame, native_video
from studio25 import clock, service
from bench26 import E23, FFMPEG
from bench25 import settings as visor_preset


def frame_delta(clip, path, frame, helper):
    doc=read(path)
    w,h=doc["width"],doc["height"]
    data=subprocess.check_output([FFMPEG,"-v","error","-i",str(clip),"-vf",f"select=eq(n\\,{frame})",
                                  "-frames:v","1","-pix_fmt","rgb24","-f","rawvideo","-"])
    actual=np.frombuffer(data,np.uint8).reshape((h,w,3))
    expected=np.asarray(native_frame(path,frame,helper).convert("RGB"))
    return float(np.abs(actual.astype(np.int16)-expected).mean())


def review(folder):
    folder.mkdir(exist_ok=True)
    source=folder/"inputs"
    source.mkdir(exist_ok=True)
    for name in ("Pilot performance.wav","Pilot performance (Vocals).wav","Pilot performance.words.json"):
        shutil.copyfile(E23/"studio-fixture"/name,source/name)
    audio=source/"Pilot performance.wav"
    art=audio.with_suffix(".png")
    shutil.copyfile(COVER,art)
    immutable={p:digest(p) for p in source.iterdir()}
    app=BASE/"macos/dist/Protoke.app"
    renderer=app/"Contents/MacOS/protokerender"
    item=dict(audio=str(audio),cover=str(art),vocals=str(source/"Pilot performance (Vocals).wav"),face=False)
    base=dict(experimentalAcousticPilot=True,reuseJson=True,director=False,interruptible=True,
              waveform="off",recognise=True,visualMode="still",**visor_preset())

    def prepare(api,item,payload=None):
        request=dict(base,tracks=[item]) | (payload or {})
        job=api.call("studio/prepare",request)["jobId"]
        status,stages=api.done(job)
        assert status["status"]=="review" and status["review"][0]["state"]=="ready",status
        return job,api.call(f"studio/{job}/0/track"),stages

    def preview(api,job,name,at=2.4,**changes):
        args=dict(jobId=job,track=0,position=at,renderer="native")|changes
        start=time.perf_counter()
        response=api.call("studio/gpu-preview",args)
        duration=time.perf_counter()-start
        doc=response["composition"]
        copy=folder/name
        copy.mkdir(exist_ok=True)
        for i,layer in enumerate(doc["layers"]):
            if "asset" in layer:
                p=Path(layer["asset"])
                dest=copy/f"{i}-{p.name}"
                shutil.copyfile(p,dest)
                layer["asset"]=str(dest)
        path=copy/"composition.json"
        save(path,doc)
        return path,doc,duration

    def edit(api,job,**changes):
        at=time.perf_counter()
        result=api.call("studio/director",dict(jobId=job,track=0,**changes))
        return result,time.perf_counter()-at

    def visor_track(doc):
        return next((layer["asset"] for layer in doc["layers"] if layer["kind"]=="visor"),None)

    with service(folder) as api:
        job,start,stages=prepare(api,item)
        baseline=clock(start)
        assert start["settings"]["lineCount"]==2
        assert start["acousticPilot"]["freshOwnership"]
        plain,doc,cold=preview(api,job,"artwork")
        assert not visor_track(doc) and len(doc["layers"])==2 and doc["layers"][0]["rect"][2]>=1
        assert doc["layers"][0]["kind"]=="image"
        _,switch=edit(api,job,compositionMode="protogen",lineCount=1,faceScale=.79)
        black,doc,first=preview(api,job,"protogen")
        assert doc["layers"][0]==dict(kind="solid",color=[0,0,0,1])
        native=read(visor_track(doc))
        assert native["shell"]==0 and native["geometry"]["depth"]==.45
        assert np.any(np.asarray(native_frame(black,150,renderer))[:,:,:3]>0)
        still=native_frame(black,12,renderer)
        later=native_frame(black,150,renderer)
        assert later.tobytes()!=still.tobytes()
        assert native_frame(black,12,renderer).tobytes()==still.tobytes()
        still.save(folder/"quiet.png")
        later.save(folder/"singing.png")
        edit(api,job,faceVisor="flat")
        _,flat,_=preview(api,job,"flat")
        assert visor_track(flat).endswith(".ass")
        edit(api,job,faceVisor="curved",compositionMode="hybrid",compositionSide="right",lineCount=2,applyProfile="gentle")
        _,doc,before=preview(api,job,"hybrid-initial")
        assert doc["layers"][0]["kind"]=="image" and doc["layers"][0]["rect"][2]>=1
        assert read(visor_track(doc))["horizontalCenter"]>.5
        changed,regen=edit(api,job,regenerate=True)
        hy,doc,working=preview(api,job,"hybrid")
        assert changed["settings"]["directorSeed"] and changed["settings"]["lineCount"]==2
        assert clock(api.call(f"studio/{job}/0/track"))==baseline
        selected=api.call(f"studio/{job}/0/track")["settings"]
        assert selected["faceDials"]==start["settings"]["faceDials"]==visor_preset()["faceDials"]

        identical={}
        ref=hashlib.sha256(native_frame(hy,144,renderer).tobytes()).hexdigest()
        for mode in ("referenced","portable"):
            project=api.call("studio/project-save",dict(jobId=job,track=0,destination=str(folder/mode),
                                                        referenceMedia=mode=="referenced"))
            again,reopened,_=prepare(api,dict(project=project["manifest"],audio=str(audio)))
            assert clock(reopened)==baseline and reopened["settings"]["compositionMode"]=="hybrid"
            assert reopened["settings"]["faceDials"]==start["settings"]["faceDials"]
            frame,__,___=preview(api,again,mode+"-reopened")
            identical[mode]=hashlib.sha256(native_frame(frame,144,renderer).tobytes()).hexdigest()==ref
            assert identical[mode],mode
            api.call("studio/discard",dict(jobId=again))

        video=audio.with_suffix(".mp4")
        cmd=dict(jobId=job,track=0,renderer="native",outputs={"0":"replace"})
        api.call("studio/render",cmd)
        api.call("studio/cancel",dict(jobId=job))
        stopped,_=api.done(job)
        assert stopped["status"]=="cancelled" and not video.exists()
        api.call("studio/render",cmd)
        exported,render_stages=api.done(job)
        assert exported["status"]=="done" and video.is_file(),exported
        target=folder/"studio-export.mp4"
        video.rename(target)
        same=float(frame_delta(target,hy,144,renderer))
        assert same<10,same
        compatibility,other,_ = prepare(api,item,dict(compositionMode="protogen",lineCount=1))
        assert clock(other)==baseline
        api.call("studio/render",dict(cmd,jobId=compatibility,renderer="compatibility"))
        done,_=api.done(compatibility)
        assert done["status"]=="done" and video.exists(),done
        video.rename(folder/"compatibility.mp4")

    assert {p:digest(p) for p in immutable}==immutable
    assert not (folder/"empty-e22").exists()
    save(folder/"studio.json",dict(stages=stages,qualifies=start["acousticPilot"],samePublishedClock=True,
        materialsUnchanged=True,appearanceWithoutPrepare=True,settingsOnlySeconds=switch,
        planRegenerateSeconds=regen,coldRecipeSeconds=cold,firstProtogenSeconds=first,
        initialHybridRecipeSeconds=before,refreshedHybridRecipeSeconds=working,identicalReopen=identical,
        previewExportMeanRGBError=same,restart=True,compatibility=True,renderStages=render_stages))
    print("Studio geometry, artwork, controls, persistence and export passed")


if __name__=="__main__":
    review(RUN/(sys.argv[1] if len(sys.argv)>1 else "studio"))
