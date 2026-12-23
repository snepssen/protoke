"""Signed local Studio service, persistence, runtime and renderer verification."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import time

import numpy as np

from bench26 import BASE, COVER, E23, OUT, FFMPEG, digest, native_frame, native_video, read, save
from studio25 import clock, service
from bench25 import settings as visor_settings


def decoded_frame(video, n, width, height):
    data = subprocess.check_output([FFMPEG, "-v", "error", "-i", str(video), "-vf", f"select=eq(n\\,{n})",
                                    "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
    return np.frombuffer(data, np.uint8).reshape((height, width, 3))


def exercise(root):
    root.mkdir(exist_ok=True)
    inputs = root/"inputs"
    inputs.mkdir(exist_ok=True)
    for name in ("Pilot performance.wav", "Pilot performance (Vocals).wav", "Pilot performance.words.json"):
        shutil.copyfile(E23/"studio-fixture"/name, inputs/name)
    audio = inputs/"Pilot performance.wav"
    cover = audio.with_suffix(".png")
    shutil.copyfile(COVER, cover)
    immutable = {p:digest(p) for p in inputs.iterdir()}
    item = dict(audio=str(audio), vocals=str(inputs/"Pilot performance (Vocals).wav"), cover=str(cover), face=True)
    helper = BASE/"macos/dist/Protoke.app/Contents/MacOS/protokerender"

    def prepare(api, item, active, pilot=True):
        payload = dict(tracks=[item],interruptible=True,recognise=True,automationPreset="off",director=active,
                       waveform="off",reuseJson=True,format="landscape",experimentalAcousticPilot=pilot,
                       face=True,**visor_settings())
        jid = api.call("studio/prepare",payload)["jobId"]
        row,stages = api.done(jid)
        assert row["status"]=="review" and row["review"][0]["state"]=="ready",row
        return jid,api.call(f"studio/{jid}/0/track"),stages

    def capture(api, jid, name, renderer="native"):
        started = time.perf_counter()
        composition = api.call("studio/gpu-preview",dict(jobId=jid,track=0,position=2.4,renderer=renderer))["composition"]
        elapsed = time.perf_counter()-started
        folder = root/name
        folder.mkdir(exist_ok=True)
        for i,layer in enumerate(composition["layers"]):
            if "asset" in layer:
                asset=Path(layer["asset"])
                preserved=folder/f"{i}-{asset.name}"
                shutil.copyfile(asset,preserved)
                layer["asset"]=str(preserved)
        plan=folder/"composition.json"
        save(plan,composition)
        return plan,elapsed

    def frame_hash(recipe, n):
        return hashlib.sha256(native_frame(recipe,n,helper).tobytes()).hexdigest()

    with service(root) as api:
        off,classic,_ = prepare(api,item,False,False)
        assert not classic["settings"]["director"] and not classic.get("acousticPilot")
        cmd=dict(jobId=off,track=0,renderer="compatibility",outputs={"0":"replace"})
        api.call("studio/render",cmd)
        status,_=api.done(off)
        classic_video=audio.with_suffix(".mp4")
        assert status["status"]=="done" and classic_video.is_file(),status
        classic_video.rename(root/"compatibility.mp4")
        api.call("studio/discard",dict(jobId=off))

        jid,track,stages = prepare(api,item,True)
        assert clock(track)==clock(classic)
        assert track["acousticPilot"]["protectedProjection"] and track["acousticPilot"]["freshOwnership"]
        assert track["settings"]["faceDials"]==visor_settings()["faceDials"]
        base,cold=capture(api,jid,"initial-preview")
        a=frame_hash(base,60)
        frame_hash(base,160)
        assert frame_hash(base,60)==a
        warm_copy,warm=capture(api,jid,"warm-preview")
        assert frame_hash(warm_copy,60)==a

        at=time.perf_counter()
        changed=api.call("studio/director",dict(jobId=jid,track=0,applyProfile="gentle",regenerate=True,
                                             directorArtwork="depth",directorPitch="subtle"))
        regen=time.perf_counter()-at
        assert changed["settings"]["directorProfile"]=="gentle" and changed["settings"]["directorSeed"]
        next_recipe,refreshed=capture(api,jid,"regenerated-preview")
        b=frame_hash(next_recipe,60)
        assert a!=b and clock(api.call(f"studio/{jid}/0/track"))==clock(track)

        saves={}
        for packing in ("referenced","portable"):
            project=api.call("studio/project-save",dict(jobId=jid,track=0,destination=str(root/packing),
                                                      referenceMedia=packing=="referenced"))
            manifest=Path(project["manifest"])
            record=read(manifest)["assets"]["direction"]
            data=manifest.parent/record["path"]
            assert digest(data)==record["sha256"]
            snapshot=read(data)
            assert snapshot["plan"]["seed"]==changed["settings"]["directorSeed"]
            assert snapshot["plan"]["schema"]=="protoke.scene-plan/2"
            again,reopened,_=prepare(api,dict(project=str(manifest),audio=str(audio)),False)
            assert clock(reopened)==clock(track)
            assert reopened["settings"]["directorProfile"]=="gentle"
            other,_=capture(api,again,f"{packing}-preview")
            assert frame_hash(other,60)==b,packing
            api.call("studio/discard",dict(jobId=again))
            saves[packing]=dict(sha256=record["sha256"],sameFrame=True,pitch=snapshot["plan"]["inputs"]["pitch"])

        command=dict(jobId=jid,track=0,renderer="native",outputs={"0":"replace"})
        api.call("studio/render",command)
        api.call("studio/cancel",dict(jobId=jid))
        stopped,_=api.done(jid)
        assert stopped["status"]=="cancelled" and not classic_video.exists(),stopped
        api.call("studio/render",command)
        status,export_stages=api.done(jid)
        assert status["status"]=="done" and classic_video.exists(),status
        classic_video.rename(root/"studio-export.mp4")
    assert immutable=={p:digest(p) for p in immutable} and not audio.with_suffix(".scene.json").exists()
    assert not (root/"empty-e22").exists()
    doc=read(next_recipe)
    assert sum(layer["kind"]=="visor" for layer in doc["layers"])==1
    fps=doc["frameRate"]["numerator"]/doc["frameRate"]["denominator"]
    parity={}
    for rate in (30,60):
        dest=root/f"parity-{rate}.json"
        save(dest,dict(doc,frameRate=dict(numerator=rate,denominator=1)))
        video=root/f"parity-{rate}.mp4"
        bench=native_video(dest,video,audio,helper)
        samples=[]
        for t in (1,2.4,6.45):
            i=round(rate*t)
            exported=decoded_frame(video,i,doc["width"],doc["height"])
            preview=np.array(native_frame(dest,i,helper))[:,:,:3]
            error=float(np.abs(preview.astype("f")-exported).mean())
            assert error<12,error
            samples.append(dict(frame=i,meanRGBError=error))
        parity[rate]=dict(bench,previewExport=samples)
    exported=decoded_frame(root/"studio-export.mp4",round(2.4*fps),doc["width"],doc["height"])
    preview=np.array(native_frame(next_recipe,round(2.4*fps),helper))[:,:,:3]
    actual=float(np.abs(preview.astype("f")-exported).mean())
    assert actual<12,actual
    save(root/"studio.json",dict(stages=stages,exportStages=export_stages,qualified=track["acousticPilot"],
         saved=saves,seed=changed["settings"]["directorSeed"],coldPreviewSeconds=cold,warmPreviewSeconds=warm,
         regenerateSeconds=regen,regeneratedPreviewSeconds=refreshed,repeatedSeekSHA256=b,
         immutableInputs=True,cancelledAndRestarted=True,compatibilityExport=True,actualExportMeanRGBError=actual,parity=parity))
    print("Studio qualified, reopened, cancelled, exported and compared",flush=True)


if __name__=="__main__":
    exercise(OUT/(sys.argv[1] if len(sys.argv)>1 else "studio"))
