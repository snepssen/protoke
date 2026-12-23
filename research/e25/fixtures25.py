"""Repeatable channel fixtures using the exact private idle geometry."""
from dataclasses import replace
import math
import sys

from bench25 import OUT, digest, native_video, recipe, save, settings
import face_performance
import face_presets
import face_visor


class Spec:
    rate=48000

    def __init__(self, value):
        self.at=value


def samples(case,t):
    a=1<=t<2.8
    pulse = a and min(abs(t-x) for x in (1,1.22,1.44,1.66,1.88))<.031
    active = case not in ("silence","instrumental","eyelids","directional") and a
    pitch = 270. if active else 0.
    if case=="glide":
        pitch = 200+190*(t-1) if active else 0.
    if case=="vibrato" and active:
        pitch += 19*math.sin(5.5*math.tau*t)
    tag = "low resonance" if case=="hum" else "narrow tone" if case=="whistle" else "voiced"
    on=off=0.
    continuity = .93 if active else 0.
    if pulse and case in ("renewed vowels","stutter","digital"):
        on,off,continuity=.92,.67,.23
    if case=="frication":
        tag = "frication"
        pitch = 0.
    if case=="silence":
        a=False
    level = (.10 if case=="quiet" else .89) if active else 0.
    energy=.8 if case=="instrumental" else .2+level*.5
    return level,active,on,off,continuity,pitch,.85 if tag=="frication" else 0.,tag,energy,on*.5


def primary():
    root=OUT/"fixtures"
    root.mkdir(exist_ok=True)
    s=settings()
    face=face_presets.to_face(s["faceDials"])
    result={}
    for case in ("silence","quiet","sustain","glide","vibrato","renewed vowels","stutter","digital","frication",
                 "rapid consonants","delayed entry","instrumental","release","eyelids","directional","hum","whistle"):
        words=[dict(text="oh",start=1.,end=2.8)] if case=="renewed vowels" else []
        if case=="rapid consonants":
            words=[dict(text="maps",start=1,end=1.48),dict(text="steps",start=1.55,end=2.13)]
        p=face_performance.Performance(face,words,4,s,Spec(lambda t:samples(case,t)))
        if case=="directional":
            p.poses=[replace(v,angles=(25*math.sin(i/26),10*math.cos(i/35),0)) for i,v in enumerate(p.poses)]
        if case=="eyelids":
            p.poses=[replace(v,eyes=(1-.95*max(0,math.cos((i-80)*math.pi/28)) if abs(i-80)<14 else 1.,v.eyes[1]))
                     for i,v in enumerate(p.poses)]
        assert p.pose_at(3.9).mouth.values()==face.mouth.values()
        if case=="renewed vowels":
            assert any(q.cue=="observed restart" for q in p.poses)
            assert all(q.cue!="rest" for q in p.poses[50:130])
        if case in ("sustain","vibrato","glide"):
            assert all(q.cue=="continuous resonance" for q in p.poses[58:120])
        asset=root/(case.replace(" ","-")+".visor.json")
        save(asset,face_visor.compile_track(p,s))
        result[case]=dict(
            asset=asset.name,sha256=digest(asset),poseSamples=[
                dict(sample=round(i*p.rate/face_performance.FPS),cue=v.cue,mouth=v.mouth.values(),
                     eyes=v.eyes,gaze=v.gaze,angles=v.angles,position=v.position,light=v.lighting,
                     pitch=v.pitch,energy=v.energy,activity=v.activity)
                for i,v in enumerate(p.poses)])
    save(root/"states.json",result)


def high_resolution():
    root=OUT/"visuals"
    fs=OUT/"fixtures/directional.visor.json"
    comparisons={}
    for h in (1440,2160):
        scene=recipe(root,f"turn-{h}",[dict(kind="visor",asset=str(fs))],4,w=h*16//9,h=h)
        comparisons[h]=native_video(scene,root/f"turn-{h}.mp4")
    save(root/"high-resolution.json",comparisons)


if __name__=="__main__":
    primary()
    if sys.argv[1:] == ["encode"]:
        high_resolution()
