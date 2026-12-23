"""Verify rest pixels, packet clocks and headless preview throughput."""
import json
from pathlib import Path
import re
import subprocess
import sys
import time

from bench25 import BASE_RENDER, E24_APP, FFPROBE, NATIVE, OUT, compile_scene, digest, native_evidence, native_frame, native_video, read, recipe, save, settings
import audio_visuals
import face_audio
import face_performance


def packet_clock(path):
    d=json.loads(subprocess.check_output([FFPROBE,"-v","error","-select_streams","v:0","-show_packets","-show_streams",
                                         "-show_entries","packet=pts:stream=time_base,avg_frame_rate","-of","json",str(path)]))
    samples=sorted(int(row["pts"]) for row in d["packets"])
    from fractions import Fraction
    unit=Fraction(d["streams"][0]["time_base"])
    fps=Fraction(d["streams"][0]["avg_frame_rate"])
    changed=sum(abs((b-a)*unit*fps-1)>unit*fps for a,b in zip(samples,samples[1:]))
    assert len(samples)==len(set(samples)) and changed==0
    return dict(packets=len(samples),uniquePTS=len(set(samples)),nonUniformSteps=changed)


def throughput(root,composition):
    metrics=root/"preview-metal.json"
    log=root/"preview.log"
    started=time.perf_counter()
    with log.open("wb") as error:
        subprocess.run(["/usr/bin/time","-lp",str(NATIVE),str(composition),"--output","-","--metrics",str(metrics)],
                       check=True,stdout=subprocess.DEVNULL,stderr=error)
    seconds=time.perf_counter()-started
    data=read(metrics)
    text=log.read_text()
    m=re.findall(r"^ *(\d+) +maximum resident set size",text,re.M)
    cpu=sum(float(n) for n in re.findall(r"^(?:user|sys) ([\d.]+)",text,re.M))
    frames=data["compositor"]["frameCount"]
    assert frames>0
    return dict(seconds=seconds,frames=frames,framesPerSecond=frames/seconds,
                processCPUPercent=100*cpu/seconds,maxRSSBytes=int(m[0]) if m else None,**data)


def run():
    root=OUT/"visuals"
    before=root/"flat-rest-e24.ass"
    subprocess.run([sys.executable,"-c",
        "import sys,json,face_render; face_render.write_face_ass(sys.argv[1],[],1,colour='#70D8F4',style='matrix',columns=36,dials=json.load(open(sys.argv[2])),placement='center',scale=.78,motion=0,glow=False)",
        str(before),str(OUT/"for-posting.json")],cwd=E24_APP.parents[2],check=True)
    b=recipe(root,"flat-rest-e24",[dict(kind="visor",asset=str(before))],1)
    exact=native_frame(b,0,BASE_RENDER).tobytes()==native_frame(root/"flat-rest.json",0,NATIVE).tobytes()
    assert exact
    current=read(Path.home()/"Library/Application Support/protoke/face-presets.json")["For posting"]
    assert current==read(OUT/"for-posting.json")
    e24,e25=[OUT/"full-song"/f"{mode}-Maybe One More.mp4" for mode in ("e24","e25")]
    studio=OUT/"studio-final"
    checks=dict(restPixelsEqual=exact,userPresetMatchesReadOnlyFixture=True,
                clock=dict(e24=packet_clock(e24),e25=packet_clock(e25)),
                preview=throughput(studio,studio/"parity-60.json"))
    save(OUT/"verification.json",checks)

    audio=studio/"inputs/Pilot performance.wav"
    stem=studio/"inputs/Pilot performance (Vocals).wav"
    prepared=read(studio/"preview-seed-1729.json")
    words=read(audio.with_suffix(".words.json"))
    evidence=read(OUT.parent/"e24/studio-48k-native.json")["analysis"]
    music=audio_visuals.analyse(audio,spectrum=True)
    voice=face_audio.VocalTrack.measure(stem,"ffmpeg",isolated=True)
    dest=OUT/"clips"
    duration=prepared["duration"]/1e6
    song,asset,metrics=compile_scene(dest,"timed-relaxed",settings("relaxed"),
        face_performance.Cues(voice,music,evidence),words,duration,(115.,0.,1.4))
    layers=[dict(l,asset=str(asset)) if l["kind"]=="visor" else l for l in prepared["layers"]]
    scene=recipe(dest,"timed-relaxed",layers,duration)
    result=native_video(scene,dest/"timed-relaxed.mp4",audio)
    save(dest/"timed-relaxed.json",dict(**read(scene),metrics=metrics,words=len(words),result=result))
    print("Flat idle equality, packet clocks and preview throughput",checks,flush=True)


if __name__=="__main__":
    run()
