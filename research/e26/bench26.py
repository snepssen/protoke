"""Local musical, typography, artwork and renderer verification for E26."""
from bisect import bisect_right
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

import numpy as np
from PIL import Image, ImageDraw

import artwork
import audio_visuals
import director
from director_inputs import Inputs, PROFILES, identity
import face_audio
import face_performance
import face_presets
import face_visor
import lyrics_engine
import music_structure
import render_composition
import stem_evidence

BASE = Path(__file__).resolve().parents[2]
ROOT = Path(os.environ["PROTOKE_RESEARCH_ROOT"])
RUNS = ROOT/"runs"
OUT = RUNS/"e26"
E23 = RUNS/"e23"
E24 = RUNS/"e24"
E25 = RUNS/"e25"
SWIFT = RUNS/"e26-build/release"
FFMPEG,FFPROBE = shutil.which("ffmpeg"),shutil.which("ffprobe")
NATIVE = SWIFT/"protokerender"
COVER = ROOT/"renders/protoke2/export-mom/song/Maybe One More.png"
SONGS = ("01","02","05","07","08","poor","birthday","calm")

sys.path.insert(0,str(BASE/"research/e25"))
from bench25 import native_frame,native_video,media
from verify25 import packet_clock


def read(path):
    return json.loads(Path(path).read_bytes())


def save(path,data):
    Path(path).write_text(json.dumps(data,ensure_ascii=False,separators=(",",":")))


def digest(path):
    with open(path,"rb") as f:
        return hashlib.file_digest(f,"sha256").hexdigest()


def source(key):
    return read(E23/"full-song.json")[key]


def report_source(key,label):
    row=source(key)
    src=Path(row["source"])
    assert digest(src)==row["sourceSHA256"]
    declared=[]
    stem=row.get("registeredStem")
    if stem and not row["differentStemClock"]:
        declared.append(dict(id="lead",role="vocals",path=stem,offsetUs=0,origin="supplied",sha256=digest(stem)))
        backing=Path(stem).with_name("backing.wav")
        if backing.is_file():
            declared.append(dict(id="back",role="backing-vocals",path=str(backing),offsetUs=0,
                                 origin="supplied",sha256=digest(backing)))
    tracks,warnings=stem_evidence.sources(src,"automatic",FFPROBE,declared_sources=declared)
    started=time.perf_counter()
    evidence=stem_evidence.analyse(tracks,OUT/"evidence",FFMPEG,"standard")
    feature_seconds=time.perf_counter()-started
    started=time.perf_counter()
    structure=music_structure.analyse(evidence,ffmpeg=FFMPEG,cache=OUT/"evidence")
    structure_seconds=time.perf_counter()-started
    started=time.perf_counter()
    assert music_structure.analyse(evidence,ffmpeg=FFMPEG,cache=OUT/"evidence")==structure
    warm=time.perf_counter()-started
    return row,structure,dict(song=row["song"],sourceSHA256=digest(src),analysisSeconds=structure_seconds,
        featureSeconds=feature_seconds,warmStructureSeconds=warm,warnings=warnings,sections=structure["sections"],
        tempo=structure["tempo"],methods=structure["methods"],sources=structure["provenance"]["sources"])


def crop_structure(structure,start,length):
    dt=structure["grid"]
    a,b=round(start/dt),round((start+length)/dt)
    rows=[]
    for row in structure["sections"]:
        x,y=max(start,row["start"]),min(start+length,row["end"])
        if x<y: rows.append(dict(row,start=x-start,end=y-start))
    if not rows:
        raise ValueError("The chosen passage has no scene coverage.")
    rows[0]["start"]=0.
    rows[-1]["end"]=length
    return dict(structure,duration=length,channels={k:v[a:b] for k,v in structure["channels"].items()},sections=rows)


def observed(key,start=0,length=None):
    if key=="02":
        path=E24/"full-cold-native.json"
    else:
        path=E23/source(key)["evidence"]
    a=read(path)["analysis"]
    sr=a["rate"]
    lo=round(start*sr)
    hi=round((start+length)*sr) if length is not None else a["sampleCount"]
    assert a["audioIdentity"]==source(key)["sourceSHA256"]
    return dict(a,events=[dict(e,sample=e["sample"]-lo) for e in a["events"] if lo<=e["sample"]<hi],
                trajectory=[dict(e,sample=e["sample"]-lo) for e in a["trajectory"] if lo<=e["sample"]<hi])


def timed_words(key):
    if key=="01":
        p=ROOT/"renders/protoke2/export-mom/song/Maybe One More.performance.json"
        return [w for row in read(p)["lines"] for w in row]
    return read(E23/"reference-words.json").get(key,[])


def plan_with(structure,words=(),art=None,cover=None,face=False,native=None,profile="cinematic",seed=17,**extra):
    if profile=="cinematic":
        intensity,creativity,aesthetic="moderate","high","elegant"
    else:
        intensity,creativity,aesthetic=PROFILES[profile]
    spec=Inputs.from_analysis(structure,words,art,{"enabled":face,"preset":"For posting"} if face else {},native,
                              {"cover":digest(cover) if cover else None})
    opts=dict(profile=profile,seed=seed,intensity=intensity,creativity=creativity,aesthetic=aesthetic)
    return spec,director.plan26(spec,**(opts|extra))


def style(path,words,plan,geometry="landscape"):
    if not words:
        return None
    tmp=path.with_suffix(".words.json")
    save(tmp,words)
    lyrics_engine.transcript_to_ass(tmp,path,plan["typography"],font="Arial",
        timeline=(words,None),smart=True,line_count=3,video_format=geometry,region=plan["layout"]["lyrics"])
    return path


def compile_recipe(folder,name,spec,plan,cover,lyrics=None,face=None,w=1920,h=1080,fps=60):
    k0=time.perf_counter()
    recipe=render_composition.directed_recipe({"width":w,"height":h},spec.structure["duration"],
        cover,lyrics,face,None,{"plan":plan,"structure":spec.structure,"artwork":spec.artwork,
                                "acoustic":spec.acoustic,"cache":OUT/"graphics"},fps=fps,words=spec.words)
    path=folder/f"{name}.json"
    save(path,recipe)
    return path,time.perf_counter()-k0


def face_asset(folder,spec,plan,audio,lead,native):
    stem=lead or audio
    path=folder/"voice.wav"; mix=folder/"mix.wav"
    media(stem,path); media(audio,mix)
    level=face_audio.VocalTrack.measure(path,FFMPEG,isolated=bool(lead))
    music=audio_visuals.analyse(mix,spectrum=True)
    s=dict(faceDials=read(E25/"for-posting.json"),faceStyle="matrix",faceColumns=36,faceScale=.43,
           facePlacement="center",faceGlow=True,faceColor="#70D8F4",faceVocals=True,visorPerformance="performer",
           visorSeed=1729,_directorVisor=plan["layout"]["visor"])
    s["faceScale"]=min(s["faceScale"],plan["layout"]["visor"][2])
    bpm=spec.structure["tempo"]["bpm"] or 110
    start=time.perf_counter()
    perf=face_performance.Performance(face_presets.to_face(s["faceDials"]),spec.words,spec.structure["duration"],s,
        face_performance.Cues(level,music,native),(bpm,0.,1.5),intent=plan)
    asset=folder/"character.visor.json"
    save(asset,face_visor.compile_track(perf,s))
    return asset,time.perf_counter()-start


def artwork_fixture(folder):
    cache=OUT/"artwork"
    folder.mkdir(exist_ok=True)
    start=time.perf_counter()
    art=artwork.analyse(COVER,cache,FFMPEG,FFPROBE,str(SWIFT/"protokealign"))
    elapsed=time.perf_counter()-start
    t=time.perf_counter()
    assert artwork.analyse(COVER,cache,FFMPEG,FFPROBE,str(SWIFT/"protokealign"))==art
    warm=time.perf_counter()-t
    source_box=art["source"]
    save(folder/"artwork.json",art)
    return art,dict(seconds=elapsed,warmSeconds=warm,source=source_box,textPolygons=len(art["protection"]["text"]),
                    textDetector=art["textDetector"],safeMotion=bool(art["protection"]["safeMotion"]),
                    protectedCoverage=art["protection"]["coverage"])


def full():
    folder=OUT/"full"
    folder.mkdir(exist_ok=True)
    row,structure,timing=report_source("01","full")
    art,art_t=artwork_fixture(folder)
    words=timed_words("01")
    tempo=observed("01")
    start=time.perf_counter()
    spec,plan=plan_with(structure,words,art,COVER,True,tempo,artwork_mode="depth", seed=17)
    planning=time.perf_counter()-start
    began=time.perf_counter()
    regenerated=director.plan26(spec,profile="cinematic",seed=29,intensity="moderate",creativity="high",artwork_mode="depth")
    regen=time.perf_counter()-began
    save(folder/"scene-plan.json",plan)
    save(folder/"regenerated-plan.json",regenerated)
    face,face_time=face_asset(folder,spec,plan,Path(row["source"]),row.get("registeredStem"),tempo)
    lyrics=style(folder/"directed.ass",words,plan)
    scene,compile_time=compile_recipe(folder,"composition",spec,plan,COVER,lyrics,face)
    save(folder/"preflight.json",dict(analysis=timing,artwork=art_t,planningSeconds=planning,seedSeconds=regen,
        recipeCompileSeconds=compile_time,planBytes=(folder/"scene-plan.json").stat().st_size,faceSeconds=face_time))
    result=native_video(scene,folder/"Maybe One More – E26.mp4",Path(row["source"]),NATIVE)
    clock=packet_clock(folder/"Maybe One More – E26.mp4")
    save(folder/"benchmark.json",read(folder/"preflight.json")|{"export":result,"clock":clock,
        "baseline":read(E25/"full-song/benchmark.json")["e25"]})
    print("full",result["frames"],result["seconds"],result["metal"]["compositor"],flush=True)


def repeat():
    folder = OUT/"benchmark-repeat"
    folder.mkdir(exist_ok=True)
    full_run = OUT/"full"
    analysis = read(full_run/"benchmark.json")
    target = folder/"Maybe One More – repeat.mp4"
    analysis["primaryRepeat"] = native_video(full_run/"composition.json",target,source("01")["source"],NATIVE)
    analysis["repeatClock"] = packet_clock(target)
    save(folder/"benchmark.json",analysis)
    print(analysis["primaryRepeat"]["seconds"],analysis["repeatClock"],flush=True)


def art_control():
    folder=OUT/"artwork-proof"
    folder.mkdir(exist_ok=True)
    art,timing=artwork_fixture(folder)
    row,structure,_=report_source("01","artwork")
    sw=crop_structure(structure,120.5,8)
    frames=[0,80,170,284,390]
    output={}
    for mode in ("static","depth"):
        inp,plan=plan_with(sw,[],art,COVER,False,None,"electronic",17,artwork_mode=mode)
        f,_=compile_recipe(folder,mode,inp,plan,COVER,w=1280,h=720)
        output[mode]=[np.array(native_frame(f,n,NATIVE))[:,:,:3] for n in frames]
    source=art["source"]
    rf=[.025,.025,.95,.95]
    x,y,w,h=director._contain(rf,source,1280,720)
    masks=np.zeros((720,1280),dtype=bool)
    title = [[.25,.0],[.77,.0],[.77,.22],[.25,.22]]
    sign = [[.632,.445],[.701,.445],[.701,.548],[.632,.548]]
    for polygon in [*art["protection"]["text"], title, sign]:
        pts=[[x+w*p[0],y+h*p[1]] for p in polygon]
        artwork.fill_polygon(masks,pts)
    assert masks.any()
    eq=[int(np.count_nonzero(np.any(a!=b,axis=2)&masks)) for a,b in zip(output["static"],output["depth"])]
    varied=[int(np.count_nonzero(np.any(a!=b,axis=2)&~masks)) for a,b in zip(output["static"],output["depth"])]
    assert max(eq)==0 and max(varied)>0,(eq,varied)
    clean=read(folder/"static.json")
    # Positive distortion control on the same panel and original pixels.
    clean["layers"]=[layer for layer in clean["layers"] if layer.get("asset")!=art["protection"]["overlay"]]
    art_layer=next(layer for layer in clean["layers"] if layer.get("asset")==art["protection"]["plate"])
    art_layer["values"]={"distortion":1.05,"blur":2.5}
    save(folder/"unprotected-control.json",clean)
    bad=np.asarray(native_frame(folder/"unprotected-control.json",170,NATIVE))[:,:,:3]
    assert np.count_nonzero(np.any(bad!=output["static"][2],axis=2)&masks)>0
    comps=Image.new("RGB",(1280,383))
    for i,(tag,img) in enumerate([("unprotected effect control",bad),("E26 protected",output["depth"][2])]):
        im=Image.fromarray(img)
        im.save(folder/(("unprotected" if i==0 else "protected")+".png"))
        comps.paste(im.resize((640,360)),(i*640,0))
        ImageDraw.Draw(comps).text((i*640+12,363),tag,fill=(245,244,241))
    comps.save(folder/"text-comparison.png")
    save(folder/"pixel-check.json",dict(art=timing,frames=frames,protectedPixels=int(masks.sum()),
         protectedDifferent=eq,movingOutside=varied,unprotectedDifferent=int(np.count_nonzero(np.any(bad!=output["static"][2],axis=2)&masks))))


def quality():
    """Controlled known geometry plus two repeatable hardware export examples."""
    folder = OUT/"quality"
    folder.mkdir(exist_ok=True)
    canvas = folder/"depth-fixture.png"
    w,h=1280,720
    Y,X=np.mgrid[0:h,0:w].astype(float)
    smooth=np.exp(-((X-270)/215)**2-((Y-410)/221)**2)
    field=np.stack((24+75*smooth+.022*X,38+103*smooth+.036*Y,54+78*smooth+.044*X),axis=-1)
    pic=Image.fromarray(np.uint8(field))
    dr=ImageDraw.Draw(pic)
    dr.ellipse((520,228,776,508),fill=(83,31,104),outline=(243,187,115),width=10)
    dr.ellipse((567,270,722,452),fill=(180,73,125),outline=(248,189,137),width=6)
    dr.text((340,65),"A LATE SIGNAL",fill=(247,235,208),font_size=54)
    dr.text((825,339),"SOUTH TOWER",fill=(232,224,205),font_size=25)
    dr.text((91,655),"Live study / A-016",fill=(197,234,228),font_size=18)
    pic.save(canvas)
    fg=np.zeros((h,w),np.float32)
    fg[((X-648)/134)**2+((Y-368)/148)**2<=1]=1.
    manual=Image.fromarray(np.uint8(fg*255))
    manual.save(artwork.protection_path(canvas))
    polygons=[[[x/w,y/h] for x,y in ((a,b),(c,b),(c,d),(a,d))]
              for a,b,c,d in ((326,53,820,134),(810,328,1045,377),(79,641,301,686))]
    art=dict(source=dict(width=w,height=h),protection=artwork.protection(FFMPEG,FFPROBE,canvas,folder,(w,h),
             polygons,foreground=fg,reliable=True))
    assert art["protection"]["safeMotion"]
    row,structure,_=report_source("01","quality")
    sw=crop_structure(structure,119.5,4)
    audio=folder/"passage.wav"
    media(row["source"],audio,119.5,4)
    checks={}
    for width,height in ((2560,1440),(3840,2160)):
        recipes={}
        for mode in ("protect","depth"):
            inp,p=plan_with(sw,[],art,canvas,profile="electronic",intensity="maximum",seed=21,artwork_mode=mode)
            recipes[mode],_=compile_recipe(folder,f"{height}-{mode}",inp,p,canvas,w=width,h=height)
        recipe=read(recipes["depth"])
        moving=next(layer for layer in recipe["layers"] if layer.get("asset")==art["protection"]["safeMotion"])
        assert max(abs(p["value"]) for p in moving["curves"]["x"])>0.0007
        rmask=np.zeros((height,width),dtype=bool)
        x,y,a,b=director._contain(p["layout"]["artFrame"],art["source"],width,height)
        for corners in [*polygons, [[.405,.32],[.604,.32],[.604,.705],[.405,.705]]]:
            artwork.fill_polygon(rmask,[[x+a*u,y+b*v] for u,v in corners])
        diffs=[]
        for n in (25,112,197):
            static=np.array(native_frame(recipes["protect"],n,NATIVE).convert("RGB"))
            sample=native_frame(recipes["depth"],n,NATIVE).convert("RGB")
            changed=np.any(static!=np.asarray(sample),axis=2)
            inside=int((changed&rmask).sum())
            # The foreground rectangle includes corners outside the ellipse.
            # Test the protected source and typography at their true masks below.
            if inside:
                glyphs=np.zeros_like(rmask)
                for corners in polygons:
                    artwork.fill_polygon(glyphs,[[x+a*u,y+b*v] for u,v in corners])
                ys,xs=np.ogrid[:height,:width]
                ellipse=(((xs/width-x)/a*w-648)/128)**2+(((ys/height-y)/b*h-368)/140)**2<=1
                inside=int((changed&(glyphs|ellipse)).sum())
            outside=int((changed&~rmask).sum())
            assert inside==0 and outside>100,(inside,outside)
            diffs.append(dict(frame=n,protectedChanged=inside,backgroundChanged=outside))
            if n==112:
                sample.save(folder/f"depth-{height}.png")
        vid=folder/f"depth-{height}.mp4"
        bench=native_video(recipes["depth"],vid,audio,NATIVE)
        checks[height]=dict(pixelChecks=diffs, export=bench)
        save(folder/"quality.json",checks)

    # Real artwork, same UHD before encode. Landscape and portrait reading
    # regions also contain the entire authored source.
    original,_=artwork_fixture(folder)
    sw=crop_structure(structure,195,7)
    words=[dict(w,start=w["start"]-195,end=w["end"]-195) for w in timed_words("01") if 195<=w["start"]<w["end"]<=202]
    for width,height in ((3840,2160),(1080,1920)):
        inp,p=plan_with(sw,words,original,COVER,seed=17,width=width,height=height)
        name=f"original-{height}"
        path,_=compile_recipe(folder,name,inp,p,COVER,style(folder/f"{name}.ass",words,p,
                                geometry="portrait" if height>width else "landscape"),w=width,h=height)
        native_frame(path,260,NATIVE).save(folder/f"{name}.png")



def transitions():
    folder=OUT/"transitions"
    folder.mkdir(exist_ok=True)
    report={}
    for name,key,start,secs,profile in (("build-drop","01",195.,13.,"electronic"),
        ("single-file-contrast","07",204.75,11.,"electronic"),("restrained-outro","01",232.,9.,"gentle"),
        ("conventional","calm",40.,7.,"precision")):
        row,structure,_=report_source(key,key)
        sw=crop_structure(structure,start,secs)
        audio=folder/f"{name}.wav"
        media(row["source"],audio,start,secs)
        words=[dict(w,start=w["start"]-start,end=w["end"]-start) for w in timed_words(key)
               if start<=w["start"]<w["end"]<=start+secs]
        inp,p=plan_with(sw,words,profile=profile,seed=21)
        ls=style(folder/f"{name}.ass",words,p)
        path,_=compile_recipe(folder,name,inp,p,None,ls,w=1280,h=720)
        report[name]=dict(song=row["song"],position=start,words=len(words),scenes=p["scenes"],
                          export=native_video(path,folder/f"{name}.mp4",audio,NATIVE))
        save(folder/"transitions.json",report)


def clips():
    folder=OUT/"clips"
    folder.mkdir(exist_ok=True)
    report={}
    for key in SONGS:
        row,structure,metrics=report_source(key,key)
        report[key]=metrics
        save(folder/"structure.json",report)
    cases=[("fireworks","01",120.5,"electronic"),("eeps","poor",40.,"party"),("chips","poor",62.,"electronic"),
           ("yodel","07",57.5,"electronic"),("outro","07",max(0,source("07")["masterSeconds"]-7),"gentle"),
           ("held-vowel","05",208.6,"cinematic"),("choir","02",226.,"gentle"),("chant","08",289.,"electronic"),
           ("birthday","birthday",46.,"party"),("ordinary","01",200.,"precision")]
    rend={}
    for name,key,t,profile in cases:
        row,structure,_=report_source(key,key)
        secs=min(7.,row["masterSeconds"]-t)
        sw=crop_structure(structure,t,secs)
        audio=folder/f"{name}.wav"
        media(row["source"],audio,t,secs)
        words=[dict(w,start=w["start"]-t,end=w["end"]-t) for w in timed_words(key) if t<=w["start"]<w["end"]<=t+secs]
        if name in ("fireworks","eeps","chips","yodel","chant","birthday"):
            words=[]
        if name=="held-vowel" and not words:
            # One supplied visual fixture with a broad sustained span. The
            # published lyric timing on the original project is untouched.
            words=[dict(text="Sloooooow",start=.5,end=6.3,manual=True)]
        native=observed(key,t,secs)
        if name in ("eeps","chips") and native.get("lane")=="extracted":
            native["lane"]="lead"  # registered excerpt replay, documented in report
        inp,p=plan_with(sw,words,native=native,profile=profile,seed=21,
                        pitch="expressive" if name=="held-vowel" else "subtle")
        lyrics=style(folder/f"{name}.ass",words,p)
        scene,seconds=compile_recipe(folder,name,inp,p,None,lyrics,w=1280,h=720)
        result=native_video(scene,folder/f"{name}.mp4",audio,NATIVE)
        rend[name]=dict(song=row["song"],start=t,duration=secs,profiles=profile,role=[s["role"] for s in p["scenes"]],
                        timedWords=len(words),compiled=seconds,export=result)
        save(folder/"renders.json",rend)
        print(name,result["frames"],flush=True)


def controls():
    folder=OUT/"comparisons"
    folder.mkdir(exist_ok=True)
    row,full,_=report_source("01","comparison")
    seconds=7.
    begin=5.
    sw=crop_structure(full,begin,seconds)
    words=[dict(w,start=w["start"]-begin,end=w["end"]-begin) for w in timed_words("01") if begin<=w["start"]<w["end"]<=begin+seconds]
    art,_=artwork_fixture(folder)
    audio=folder/"source.wav"
    media(row["source"],audio,begin,seconds)
    outcomes={}
    for profile in PROFILES:
        inp,p=plan_with(sw,words,art,COVER,profile=profile,seed=17,artwork_mode="static" if profile=="precision" else "depth")
        save(folder/f"{profile}-plan.json",p)
        ls=style(folder/f"{profile}.ass",words,p)
        path,c=compile_recipe(folder,profile,inp,p,COVER,ls,w=1280,h=720)
        outcomes[profile]=native_video(path,folder/f"{profile}.mp4",audio,NATIVE)
    base=dict(seed=17,profile="cinematic",intensity="moderate",creativity="high",aesthetic="elegant")
    cards=Image.new("RGB",(960,2*300))
    for i,(tag,opts) in enumerate([("baseline",{}),("intensity",{"intensity":"maximum"}),
        ("creativity",{"creativity":"low"}),("aesthetic",{"aesthetic":"wild"}),
        ("new-seed",{"seed":28}),("high-creativity-low-intensity",{"creativity":"maximum","intensity":"low"})]):
        inp,p=plan_with(sw,words,**(base|opts))
        save(folder/f"{tag}.plan.json",p)
        path,_=compile_recipe(folder,tag,inp,p,None,style(folder/f"{tag}.ass",words,p),w=1280,h=720)
        image=native_frame(path,210,NATIVE)
        image.save(folder/f"{tag}.png")
        j,k=i%3,i//3
        cards.paste(image.resize((320,180)),(320*j,300*k))
        ImageDraw.Draw(cards).text((320*j+9,300*k+189),tag.replace("-"," "),fill=(240,240,240))
    cards=cards.crop((0,0,960,510))
    cards.save(folder/"independent-controls.png")
    save(folder/"profiles.json",outcomes)


if __name__=="__main__":
    {"full":full,"art":art_control,"clips":clips,"controls":controls,"quality":quality,"transitions":transitions,"repeat":repeat}[sys.argv[1]]()
