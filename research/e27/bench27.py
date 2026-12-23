"""Private, reproducible E27 visual comparisons on frozen Protoke sources."""
from pathlib import Path
import sys
import time

import numpy as np
from PIL import Image, ImageDraw

BASE = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(BASE/"research/e26"))
import bench26 as e26

from bench26 import COVER, E25, ROOT, digest, media, native_frame, native_video, observed, read, save, timed_words
from verify25 import packet_clock
import artwork
import app
import director
from director_inputs import Inputs, PROFILES
import render_composition

RUN = ROOT/"runs/e27"
NATIVE = ROOT/"runs/e27-build/release/protokerender"
E26 = ROOT/"runs/e26"


def timings(key,start,duration):
    return [dict(w,start=w["start"]-start,end=w["end"]-start) for w in timed_words(key)
            if start<=w["start"]<w["end"]<=start+duration]


def artwork_analysis():
    return read(E26/"full/artwork.json")


def structure_for(key):
    # The frozen feature files and structural cache live in E26. Analyse a
    # read-only copy of its evidence inventory in case an input cache is absent.
    e26.OUT = RUN
    return e26.report_source(key,key)


def composition(path,structure,words,*,art=None,cover=None,mode="artwork",animated=False,
                profile="precision",lines=2,face=None,face_scale=.62,pitch="off",native=None,
                kind="landscape",w=1920,h=1080,seed=17,framing="auto",side="auto",depth="protect"):
    settings=app.normalise_settings({**app.DEFAULTS,"compositionMode":mode,"artworkFraming":framing,
           "compositionSide":side,"format":kind,"lineCount":lines,"waveform":"off","font":"Arial",
           "director":animated,"face":face is not None,"faceScale":face_scale,"visualMode":"still"})
    layout=director.composition_layout(settings,art,words,w,h,has_artwork=cover is not None)
    if animated:
        spec=Inputs.from_analysis(structure,words,art,{"enabled":face is not None},native,
                                  {"cover":digest(cover) if cover else None})
        intensity,creativity,aesthetic=PROFILES[profile]
        plan=director.plan26(spec,seed=seed,profile=profile,intensity=intensity,creativity=creativity,
                  aesthetic=aesthetic,artwork_mode=depth,width=w,height=h,pitch=pitch,composition=layout)
        structure=spec.structure
    else:
        plan=director.static_plan(layout)
    if face and face.suffix==".json":
        diag=read(face)
        place=layout["visor"]
        diag.update(horizontalCenter=place[0],placement=place[1],scale=place[2])
        face=path.with_suffix(".visor.json")
        save(face,diag)
    ass=path.with_suffix(".ass") if words else None
    d=dict(plan=plan,structure=structure,artwork=art,cache=RUN/"graphics",acoustic=plan.get("acoustic",False))
    if ass:
        app.style_lyrics(None,ass,app.directed_style(settings,d),seed,(words,None))
    doc=render_composition.recipe(dict(width=w,height=h),structure["duration"],cover,ass,face,
                                  words=words,settings=settings,direction=d)
    save(path,doc)
    return plan,doc


def visor_track(source,target,*,shell=False,orient=None,scale=None):
    a=read(source)
    a.update(shell=.58 if shell else 0.,geometry=dict(width=1.21,height=.69,taper=.15,slope=-.18,
             depth=.45,wrap=.22+.34*a["curvature"],curl=.36+.42*a["verticalCurvature"]))
    if scale is not None:
        a["scale"]=scale
    if orient:
        for row in a["frames"]:
            row[:3]=orient
    save(target,a)
    return target


def gallery():
    folder=RUN/"visuals"
    folder.mkdir(exist_ok=True)
    records={}
    frozen=E25/"visuals"
    for case in ("front","left","right","up","down","side"):
        track=visor_track(frozen/f"{case}.visor.json",folder/f"{case}.visor.json")
        d=read(frozen/f"{case}.json")
        d["layers"]=[dict(kind="visor",asset=str(track))]
        rec=folder/f"visor-{case}.json"
        save(rec,d)
        native_frame(rec,20,NATIVE).save(folder/f"visor-{case}.png")
    track=folder/"front.visor.json"
    d=read(folder/"visor-front.json")
    for h in (720,1080,1440,2160):
        rec=folder/f"neutral-{h}.json"
        w=h*16//9
        save(rec,dict(d,width=w,height=h))
        frame=native_frame(rec,20,NATIVE)
        rgba=np.asarray(frame)
        assert np.all(rgba[0,:,3]==0) and rgba[h//2,w//2,3]==0
        clean=rgba[:,:,3]>120
        y,x=np.nonzero(clean)
        bbox=[int(x.min()),int(y.min()),int(x.max()),int(y.max())]
        diameter=(bbox[2]-bbox[0]+1)/w
        assert .44<diameter<.57,(h,diameter)
        records[h]=dict(box=bbox,widthFraction=diameter,opaqueMaskPixels=int(clean.sum()),
                        nonzeroAlphaPixels=int((rgba[:,:,3]>0).sum()))
        frame.save(folder/f"neutral-{h}.png")
    synthetic=read(folder/"front.visor.json")
    synthetic["frames"]=[[*np.radians([30*np.sin(i/45),9*np.sin(i/65),4*np.sin(i/39)]),*f[3:]]
                         for i,f in enumerate(synthetic["frames"]*5)]
    track=folder/"sweep.visor.json"
    save(track,synthetic)
    for h in (720,1080,1440,2160):
        rec=folder/f"sweep-{h}.json"
        doc=dict(d,width=h*16//9,height=h,duration=4_000_000,layers=[dict(kind="solid",color=[0,0,0,1]),
                 dict(kind="visor",asset=str(track))])
        save(rec,doc)
        records[h]["sweep"]=native_video(rec,folder/f"sweep-{h}.mp4",None,NATIVE)
        assert records[h]["sweep"]["metal"]["compositor"]["visorUploadsBytes"]==0
    save(folder/"geometry.json",records)
    montage(folder/"visor-comparison.png",[
        (frozen/"flat-rest.png","Original flat Matrix"),(frozen/"front.png","E25 spherical surface"),
        (folder/"visor-front.png","E27 invisible surface"),(folder/"visor-left.png","Turn left"),
        (folder/"visor-right.png","Turn right"),(folder/"visor-side.png","Extreme diagnostic turn")])


def montage(path,items):
    size=(480,270)
    page=Image.new("RGB",(size[0]*3,310*((len(items)+2)//3)),(11,14,20))
    for i,(name,title) in enumerate(items):
        pic=Image.open(name).convert("RGBA").resize(size,Image.Resampling.LANCZOS)
        x,y=i%3*480,i//3*310
        page.paste(pic,(x,y),pic)
        ImageDraw.Draw(page).text((x+12,y+280),title,fill=(245,247,251),font_size=21)
    page.save(path)


def visual_proof():
    f=RUN/"proof"
    f.mkdir(exist_ok=True)
    _,s,_=structure_for("01")
    start=195.
    seconds=9.
    artwork_data=artwork_analysis()
    sw=e26.crop_structure(s,start,seconds)
    words=timings("01",start,seconds)
    assert len(words)>5
    art_path=f/"two-line.json"
    plain,doc=composition(art_path,sw,words,cover=COVER,art=artwork_data)
    assert doc["layers"][0]["rect"][2]>=.999 and doc["layers"][0]["rect"][3]>=.999
    still=native_frame(art_path,188,NATIVE)
    still.save(f/"two-line.png")
    p=f/"one-line.json"
    composition(p,sw,words,cover=COVER,art=artwork_data,lines=1)
    native_frame(p,188,NATIVE).save(f/"one-line.png")
    protected=f/"elegant.json"
    composition(protected,sw,words,cover=COVER,art=artwork_data,animated=True,profile="gentle",depth="depth")
    protected_frame=native_frame(protected,188,NATIVE)
    protected_frame.save(f/"elegant.png")
    samples=[]
    mask=np.zeros((1080,1920),bool)
    # Authored title, decorative Snow & Cake and the lettering on the sign.
    for a,b,c,d in ((.22,.0,.80,.225),(.632,.445,.701,.548)):
        artwork.fill_polygon(mask,[(a,b),(c,b),(c,d),(a,d)])
    for n in (30,188,300,428):
        a,b=[np.array(native_frame(r,n,NATIVE)) for r in (art_path,protected)]
        diff=np.any(a!=b,axis=2)
        assert not np.any(mask&diff),(n,int((mask&diff).sum()))
        samples.append(dict(frame=n,protected=int(mask.sum()),protectedChanged=0,outsideChanged=int((~mask&diff).sum())))
    hybrid=f/"hybrid.json"
    asset=visor_track(E25/"clips/fireworks.visor.json",f/"hybrid-input.visor.json")
    composition(hybrid,sw,words,cover=COVER,art=artwork_data,mode="hybrid",animated=True,profile="cinematic",
                face=asset,face_scale=.37,side="auto")
    native_frame(hybrid,190,NATIVE).save(f/"hybrid.png")
    electronic=f/"electronic.json"
    composition(electronic,sw,words,animated=True,profile="electronic")
    native_frame(electronic,410,NATIVE).save(f/"electronic.png")
    black=f/"matrix-black.json"
    composition(black,sw,words,mode="protogen",face=asset,face_scale=.8,lines=1)
    native_frame(black,260,NATIVE).save(f/"matrix-black.png")
    inputs=read(E26/"comparisons/baseline.plan.json")
    save(f/"frame-checks.json",dict(samples=samples,twoLine=plain["layout"],historicalSeed=inputs["seed"]))
    e26_frame=RUN/"baseline/e26-matched-time.png"
    native_frame(E26/"full/composition.json",int(start*60)+188,e26.NATIVE).save(e26_frame)
    montage(f/"composition-comparison.png",[
        (e26_frame,"E26 inset composition"),(f/"two-line.png","E27 full-frame karaoke"),
        (f/"one-line.png","E27 one-line karaoke"),(f/"elegant.png","Protected artwork lighting"),
        (f/"matrix-black.png","Protogen on black"),(f/"hybrid.png","Full-frame hybrid"),
        (f/"electronic.png","Electronic direction")])
    audio=f/"source.wav"
    media(e26.source("01")["source"],audio,start,seconds)
    for tag in ("two-line","elegant","hybrid","electronic"):
        records=native_video(f/f"{tag}.json",f/f"{tag}.mp4",audio,NATIVE)
        save(f/f"{tag}-export.json",records)


def clips():
    f=RUN/"clips"
    f.mkdir(exist_ok=True)
    results={}
    for name,key,start,seconds,case,mode,line_count in (
            ("lynn","01",120.5,8.,"fireworks","artwork",2),
            ("bucky-eeps","poor",40.,8.,"eeps","protogen",1),
            ("bucky-retriggers","poor",62.,8.,"retriggers","protogen",1),
            ("held-vowel","05",208.6,8.,"sustained","protogen",2),
            ("single-file-dense","07",167.,9.,None,"artwork",2),
            ("choir","02",227.5,8.,"counter-lines","artwork",2)):
        row,s,_=structure_for(key)
        sw=e26.crop_structure(s,start,seconds)
        words=timings(key,start,seconds)
        art=artwork_analysis() if key=="01" else None
        cover=COVER if art else None
        asset=visor_track(E25/f"clips/{case}.visor.json",f/f"{name}-input.visor.json") if case and mode=="protogen" else None
        audio=f/f"{name}.wav"
        media(row["source"],audio,start,seconds)
        plan,doc=composition(f/f"{name}.json",sw,words,art=art,cover=cover,mode=mode,animated=mode=="artwork" or name=="held-vowel",
             profile="gentle" if name in ("choir","lynn") else "cinematic",lines=line_count,face=asset,face_scale=.78,
             pitch="expressive" if name=="held-vowel" else "off",native=observed(key,start,seconds))
        video=f/f"{name}.mp4"
        bench=native_video(f/f"{name}.json",video,audio,NATIVE)
        results[name]=dict(song=row["song"],words=len(words),lineCount=line_count,export=bench)
        save(f/"clips.json",results)


def reading_and_release():
    folder=RUN/"reading"
    folder.mkdir(exist_ok=True)
    stats={}
    row,structure,_=structure_for("07")
    start,duration=81.,9.
    sw=e26.crop_structure(structure,start,duration)
    words=timings("07",start,duration)
    assert len(words)>40
    source=folder/"single-file.wav"
    media(row["source"],source,start,duration)
    for count in (1,2):
        name=f"single-file-{count}-line"
        recipe=folder/f"{name}.json"
        plan,_=composition(recipe,sw,words,lines=count,animated=True,profile="precision")
        assert plan["layout"]["lineCount"]==count
        native_frame(recipe,260,NATIVE).save(folder/f"{name}.png")
        stats[name]=dict(words=len(words),lineCount=count,
                         export=native_video(recipe,folder/f"{name}.mp4",source,NATIVE))

    # Real late sustained words with existing lead evidence. The visual
    # track is reconstructed on this excerpt without another ASR pass.
    row,structure,_=structure_for("05")
    start,duration=313.,10.
    sw=e26.crop_structure(structure,start,duration)
    words=timings("05",start,duration)
    assert max(w["end"]-w["start"] for w in words)>2
    source=folder/"sustained.wav"
    lead=folder/"sustained-lead.wav"
    media(row["source"],source,start,duration)
    media(row["registeredStem"],lead,start,duration)
    native=observed("05",start,duration)
    layout=director.composition_layout({**app.DEFAULTS,"compositionMode":"protogen","faceScale":.78},
                                      None,words,1920,1080,has_artwork=False)
    spec=Inputs.from_analysis(sw,words,character={"enabled":True},native=native)
    plan=director.plan26(spec,profile="gentle",composition=layout)
    face,_=e26.face_asset(folder,spec,plan,source,lead,native)
    recipe=folder/"sustained.json"
    _,doc=composition(recipe,sw,words,mode="protogen",face=face,face_scale=.78,
                      animated=True,profile="gentle",pitch="expressive",native=native)
    native_frame(recipe,318,NATIVE).save(folder/"sustained.png")
    stats["sustained"]=dict(words=len(words),pitchPoints=len(next(s["values"] for s in doc["signals"]
                                        if s["id"]=="vocal.pitch")),
                            export=native_video(recipe,folder/"sustained.mp4",source,NATIVE))

    # Reuse E25's controlled release mask and inspect the same mouth pattern
    # byte-for-byte before an onset and after release. Lock the camera only
    # for the comparison strip.
    track=visor_track(E25/"fixtures/release.visor.json",folder/"release.visor.json",orient=[0.,0.,0.])
    data=read(track)
    from base64 import b64decode
    packed=b64decode(data["patterns"])
    stride=data["stride"]
    def mouth(frame):
        index=int(data["frames"][frame][-1])*stride
        return bytes(b&0x55 for b in packed[index:index+stride])
    before,active,after=(21,86,188)
    assert mouth(before)==mouth(after)
    assert mouth(before)!=mouth(active)
    document=dict(read(E25/"visuals/front.json"),duration=4_000_000,
                  layers=[dict(kind="solid",color=[0,0,0,1]),dict(kind="visor",asset=str(track))])
    recipe=folder/"release.json"
    save(recipe,document)
    strips=[]
    for frame,label in zip((before,active,after),("Crooked rest","Sustained articulation","Returned to exact mouth grid")):
        path=folder/f"release-{frame}.png"
        native_frame(recipe,round(frame*60/48),NATIVE).save(path)
        strips.append((path,label))
    montage(folder/"release-comparison.png",strips)
    stats["release"]=dict(restingMouthMaskMatch=True,export=native_video(recipe,folder/"release.mp4",None,NATIVE))
    save(folder/"reading.json",stats)


def pitch_demo():
    folder=RUN/"pitch"
    folder.mkdir(exist_ok=True)
    row,structure,_=structure_for("02")
    start,duration=249.5,13.
    sw=e26.crop_structure(structure,start,duration)
    words=timings("02",start,duration)
    assert max(w["end"]-w["start"] for w in words)>5
    audio=folder/"choir-phrase.wav"
    media(row["source"],audio,start,duration)
    observed_pitch=observed("02",start,duration)
    assets={}
    for mode in ("off","expressive"):
        recipe=folder/f"{mode}.json"
        assets[mode]=composition(recipe,sw,words,animated=True,profile="gentle",
                                 pitch=mode,native=observed_pitch)[1]
    signal=next(s["values"] for s in assets["expressive"]["signals"] if s["id"]=="vocal.pitch")
    occurrence=max((p for p in signal if 2.8<p["time"]/1e6<10.5),key=lambda p:abs(p["value"]))
    assert abs(occurrence["value"])>.13,occurrence
    frame=round(occurrence["time"]*60/1e6)
    images=[]
    for mode in ("off","expressive"):
        path=folder/f"{mode}.png"
        native_frame(folder/f"{mode}.json",frame,NATIVE).save(path)
        images.append(np.asarray(Image.open(path)))
    changed=int(np.any(images[0]!=images[1],axis=2).sum())
    assert changed>20,changed
    stats=native_video(folder/"expressive.json",folder/"choir-pitch.mp4",audio,NATIVE)
    save(folder/"pitch.json",dict(song=row["song"],words=len(words),frame=frame,signal=signal,
                                matchingFrameChangedPixels=changed,export=stats))


def supplement():
    folder=RUN/"supplement"
    folder.mkdir(exist_ok=True)
    stats={}
    for name,key,start,seconds,profile in (("lynn-visor","01",120.5,8.,"precision"),
                                           ("single-file-transition","07",204.75,11.,"electronic")):
        row,s,_=structure_for(key)
        sw=e26.crop_structure(s,start,seconds)
        words=timings(key,start,seconds)
        visor=(visor_track(E25/"clips/fireworks.visor.json",folder/"lynn-preserved.visor.json")
               if name=="lynn-visor" else None)
        audio=folder/f"{name}.wav"
        media(row["source"],audio,start,seconds)
        recipe=folder/f"{name}.json"
        p,_=composition(recipe,sw,words,mode="protogen" if visor else "artwork",animated=True,
                        profile=profile,face=visor,face_scale=.78,native=observed(key,start,seconds))
        stats[name]=dict(song=row["song"],position=start,roles=[s["role"] for s in p["scenes"]],
                         export=native_video(recipe,folder/f"{name}.mp4",audio,NATIVE))
    save(folder/"scenes.json",stats)


def full():
    f=RUN/"full"
    f.mkdir(exist_ok=True)
    start=time.perf_counter()
    row,s,metrics=structure_for("01")
    words=timed_words("01")
    native=observed("01")
    art=artwork_analysis()
    recipe=f/"composition.json"
    began=time.perf_counter()
    plan,_=composition(recipe,s,words,art=art,cover=COVER,animated=True,profile="gentle",native=native,depth="depth")
    elapsed=time.perf_counter()-began
    save(f/"plan.json",plan)
    save(f/"before-export.json",dict(analysis=metrics,compileSeconds=elapsed,
                                    preparationSeconds=time.perf_counter()-start))
    target=f/"Maybe One More – E27.mp4"
    native_frame(recipe,11900,NATIVE).save(f/"karaoke.png")
    bench=native_video(recipe,target,row["source"],NATIVE)
    clock=packet_clock(target)
    assert clock["packets"]==clock["uniquePTS"] and clock["nonUniformSteps"]==0
    save(f/"benchmark.json",read(f/"before-export.json") | dict(export=bench,clock=clock,
         baseline=read(E26/"benchmark-repeat/benchmark.json")["primaryRepeat"]))
    print("full",bench["frames"],bench["seconds"],flush=True)


if __name__=="__main__":
    {"geometry":gallery,"proof":visual_proof,"clips":clips,"full":full,"reading":reading_and_release,"pitch":pitch_demo,"supplement":supplement}[sys.argv[1]]()
