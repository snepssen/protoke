"""Exercise the bundled Studio service and Metal export without an E22 cache."""
from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from sound_inputs import R, digest, save
from studio23 import Studio, render_comparison
import studio23

OUT=R/"runs/e24"
E23=R/"runs/e23"
APP=Path(__file__).resolve().parents[2]/"macos/dist/Protoke.app"
CLIS=APP/"Contents/MacOS"


@contextmanager
def service(root,models):
    with tempfile.TemporaryDirectory(dir=root) as folder:
        ready=Path(folder)/"ready"
        env={**os.environ,"PROTOKE_E23_CLI":str(CLIS/"protokepilot"),
             "PROTOKE_E23_CACHE":str(root/"empty-e22"),"PROTOKE_E24_MODELS":str(models),
             "PROTOKE_RENDER_CLI":str(CLIS/"protokerender"),"PROTOKE_PHONETIC_CLI":str(CLIS/"protokealign"),
             "HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1"}
        backend=APP/"Contents/Resources/Backend/app.py"
        with (root/"service.log").open("wb") as log:
            proc=subprocess.Popen([sys.executable,"-B",str(backend),"--native-service",str(ready)],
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


def run(root,models):
    root.mkdir(exist_ok=True)
    inputs=root/"inputs"
    inputs.mkdir(exist_ok=True)
    for name in ("Pilot performance.wav","Pilot performance (Vocals).wav","Pilot performance.png","Pilot performance.words.json"):
        shutil.copyfile(E23/"studio-fixture"/name,inputs/name)
    source=inputs/"Pilot performance.wav"
    transcript=source.with_suffix(".words.json")
    before={str(p):digest(p) for p in (source,transcript)}
    item=dict(audio=str(source),vocals=str(inputs/"Pilot performance (Vocals).wav"),cover=str(source.with_suffix(".png")))
    def prepare(api,enabled,item):
        payload=dict(tracks=[item],interruptible=True,recognise=True,automationPreset="off",director=False,
                     waveform="off",reuseJson=True,format="landscape",experimentalAcousticPilot=enabled)
        jid=api.call("studio/prepare",payload)["jobId"]
        row,stages=api.done(jid)
        assert row["status"]=="review", row.get("errors")
        return jid,api.call(f"studio/{jid}/0/track"),stages
    def clock(track):
        return [(w["text"],w["start"],w["end"],w.get("manual"),w.get("timing_reliable")) for w in track["words"]]
    report={}
    with service(root,root/"no-model-assets") as api:
        jid,track,_=prepare(api,True,item)
        assert track["acousticPilot"]["status"]=="fallback"
        report["unqualifiedDetail"]=track["acousticPilot"]["detail"]
        api.call("studio/discard",dict(jobId=jid))
    with service(root,models) as api:
        jid,ordinary,stages=prepare(api,False,item)
        assert ordinary.get("acousticPilot") is None and "acousticPilot" not in stages
        api.call("studio/discard",dict(jobId=jid))
        jid,track,stages=prepare(api,True,item)
        assert clock(track)==clock(ordinary)
        assert track["acousticPilot"]["status"]=="ready" and track["acousticPilot"]["freshOwnership"]
        assert track["acousticPilot"]["protectedProjection"] and not track["acousticPilot"]["cached"]
        assert not (root/"empty-e22"/"acoustic-pilot-v1"/"projection").exists()
        report.update(stages=stages,pilot=track["acousticPilot"],wordClockUnchanged=True,
                      sourceWords=len(track["words"]),modes={})
        for mode in ("word","syllable","sound","adaptive"):
            projected=api.call("studio/pilot-presentation",dict(jobId=jid,track=0,mode=mode))
            assert clock(projected)==clock(track)
            report["modes"][mode]=sum(len(w.get("karaokeUnits",[]))>1 for w in projected["words"])
        assert report["modes"]["sound"]>0 and report["modes"]["word"]==0
        print("Studio opt-in and four display modes",report,flush=True)
        preview=api.call("studio/gpu-preview",dict(jobId=jid,track=0,position=2,renderer="metal"))
        comp=preview["composition"]
        counts={}
        for c in comp.get("cues",[]):
            counts[c["text"]]=counts.get(c["text"],0)+1
        target=next(c["text"] for c in comp.get("cues",[]) if c["offset"] and counts[c["text"]]>=2)
        studio23.CLIS=CLIS
        report["render"]=render_comparison(root,comp,source,target)
        project=api.call("studio/project-save",dict(jobId=jid,track=0,destination=str(root/"reopened"),referenceMedia=True))
        reopened,other,_=prepare(api,True,dict(project=project["manifest"],audio=item["audio"]))
        assert clock(other)==clock(track) and other["acousticPilot"]["freshOwnership"] and not other["acousticPilot"]["cached"]
        assert [w.get("karaokeUnits") for w in other["words"]]==[w.get("karaokeUnits") for w in track["words"]]
        api.call("studio/discard",dict(jobId=reopened))
        response=api.call("studio/render",dict(jobId=jid,track=0,renderer="metal",outputs={"0":"replace"}))
        status,stages=api.done(response["jobId"])
        assert status["status"]=="done", status.get("errors")
        report.update(reopenedFresh=True,studioExport=dict(stages=stages,results=status["results"]),
                      archiveProjectionPresent=False)
    assert before=={str(p):digest(p) for p in (source,transcript)}
    report["sourceAudioAndTranscriptUnchanged"]=True
    save(root/"studio-parity.json",report)


if __name__=="__main__":
    run(OUT/"studio",Path(sys.argv[1]))
