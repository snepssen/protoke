"""Compare native ownership and visible cuts against the frozen Python algorithms."""
from collections import Counter
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

import numpy as np
import soundfile as sf
from sound_inputs import R, digest, read, save

os.environ["E10_DIR"] = str(R / "runs/e10")
from acoustics18 import Models, analyse
from audit20 import bounds_for, window_for
from continuity import Model, context, direct
from decoder20 import edge_eligibility, relation_index, solve, word_catalog
from decoder21 import Overlay, window_with
from edges import adaptive
from experiment22 import temporal_scores
from features import measure
from fusion22 import accepted, published_view, resolve
from groups19 import Evidence, Window
from hierarchy19 import route_for
from lattice18 import routes
from orthography22 import UNKNOWN_RANGES, clusters_for, map_word, mode_segments
from song20 import group_data, presentation
from states import make_row

OUT = R / "runs/e24"
E23 = R / "runs/e23"
BIN = R / "runs/e24-build/release/protokepilot"
ESPEAK = shutil.which("espeak-ng")
FAMILIES = ("breath", "closure", "nasal", "noise", "vowel")


def word_input(text, a, b, locked=False, language="en-US", recognised=None, supplied=None):
    return dict(text=text,startSample=a,endSample=b,locked=locked,language=language,
                recognised=recognised,supplied=supplied)


def encode_routes(lattice):
    return [dict(text=r["text"],kind=r["kind"],penalty=r["penalty"],
                 groups=[dict(family=f,phones=p) for f,p in r["groups"]]) for r in lattice]


def row_input(x,p,z,rate,hop,frames,words,**extras):
    return dict(rate=rate,hop=hop,sampleCount=frames,x=x.ravel(),p=p.ravel(),context=context(x).ravel(),
                z=z.ravel(),words=words,**extras)


def observation(u, temporal):
    return dict(id=u["id"],span=dict(start=u["start"],end=u["end"]),score=u["score"],
                sources=u["sources"],family=[u["sound"]["probability"][k] for k in FAMILIES],
                temporal=[temporal[u["id"]][k] for k in FAMILIES],selected=u["selected"])


def invoke(source,target,*args):
    subprocess.run([str(BIN),str(source),str(target),"--ownership",str(OUT/"ownership.json"),
                    "--espeak",ESPEAK,*args],check=True)
    return read(target)


def replay(payload,target):
    with tempfile.TemporaryDirectory(dir=OUT) as folder:
        source=Path(folder)/"replay.json"
        save(source,payload)
        return invoke(source,target,"--ownership-replay")


def role_tuple(e, origin=0):
    side=0 if e["side"]=="onset" else 1
    return e["group"],side,e["sample"]-origin,tuple(e["occurrenceIds"])


def native_role(e):
    return e["group"],e["side"],e["sample"],tuple(e["ids"])


def python_sets(rows,origin):
    return [{role_tuple(v,origin) for v in accepted(w).values()} for w in rows]


def compare_sets(got,wanted):
    return dict(rows=len(wanted),matchingRows=sum(a==b for a,b in zip(got,wanted)),
                reference=sum(map(len,wanted)),native=sum(map(len,got)),
                same=sum(len(a&b) for a,b in zip(got,wanted)),
                examples=[dict(index=i,missing=sorted(b-a),extra=sorted(a-b))
                          for i,(a,b) in enumerate(zip(got,wanted)) if a!=b][:6])


def normalized_native(result, field):
    d=result["diagnostic"]
    return [{native_role(e) for e in w} for w in (d[field] if field=="accepted" else [x["roles"] for x in d[field]])]


def displays(words):
    return {(r["text"],r["startSample"],r["endSample"],m,
             tuple((p["startSample"],p["endSample"],p["text"],p["startKind"]) for p in chunks))
            for r in words for m,chunks in r["presentation"].items()}


def shifted_projection(rows,origin):
    for w in rows:
        yield dict(w,startSample=w["startSample"]-origin,endSample=w["endSample"]-origin,
            presentation={m:[dict(p,startSample=p["startSample"]-origin,endSample=p["endSample"]-origin)
                             for p in spans] for m,spans in w["presentation"].items()})


def compare_display(native,wanted):
    got,expected=displays(native),displays(wanted)
    return dict(native=len(got),reference=len(expected),same=len(got&expected),
                exampleMissing=sorted(expected-got)[:3],exampleExtra=sorted(got-expected)[:3])


def synthesise(view, word, offset, glyphs):
    normal=(word["phoneticPath"]["text"] or word["text"]).casefold()==word["text"].casefold()
    groups=view["groups"]
    mapping=map_word(glyphs[view["text"]],groups,word["language"] if normal else None,
                     reduced=word["phoneticPath"]["source"].startswith(("reduction","reduced")))
    parts=mode_segments(view,mapping)
    display={}
    for mode in ("syllable","sound","mixed"):
        if len(parts[mode]) > 1:
            display["adaptive" if mode=="mixed" else mode]=[
                dict(startSample=p["startSample"]-offset,endSample=p["endSample"]-offset,
                     text="".join(c["text"] for c in mapping["graphemes"][slice(*p["graphemeRange"])]),
                     startKind=p["startKind"]) for p in parts[mode]]
    w=view["publishedWord"]
    return dict(text=view["text"],startSample=w["startSample"]-offset,endSample=w["endSample"]-offset,
                presentation=display)


def archive(overlay):
    prior=read(R/"runs/e20/adaptive.json")["clips"]
    songs=read(R/"runs/e23/strict-projection.json")["clips"]
    strict=read(R/"runs/e22/song-diagnostics.json")["additive"]
    summary={}
    build=dict(helper=digest(BIN),ownership=digest(OUT/"ownership.json"))
    for k,data in prior.items():
        audio,w=window_for(k)
        rate,origin,frames=w.rate,audio["masterOffset"],w.frames
        row=dict(x=w.evidence.x,t=w.evidence.t,p=w.evidence.p,sr=rate)
        cand=overlay.candidates(w.items,row,w.evidence.curves,k,origin,"lead")
        temporal=temporal_scores(overlay,cand)
        lattice=read(R/f"runs/e18/{k}.alignment.json")["pronunciations"]
        preferred=[q["pronunciationRoute"] for q in read(R/"runs/e19/hierarchy.json")["clips"][k]["words"]]
        words=[]
        for word in data["words"]:
            p=word["publishedWord"]
            a,b=p["startSample"],p["endSample"]
            language=None if any(a/rate<h and b/rate>l for l,h in UNKNOWN_RANGES.get(k,[])) else "en-US"
            words.append(word_input(word["text"],a-origin,b-origin,p["manualLock"],language))
        with np.load(R/f"runs/e12/{k}.npz") as source:
            x,p,z=source["x"],source["p"],source["z"]
        payload=row_input(x,p,z,rate,int(row["t"][1]),frames,words,
            lattices=[encode_routes(q["lattice"]) for q in lattice],preferred=preferred,
            archived=dict(coherence=w.evidence.coherence.ravel(),curves=w.evidence.curves,restart=w.evidence.restart,
                          observations=[observation(u,temporal) for u in w.items]))
        result=replay(payload,OUT/f"archive-{k}.json")
        active=python_sets(data["words"],origin)
        resolved=[set(q) for q in active]
        for c in strict[k]["changes"]:
            resolved[c["word"]].add(role_tuple(c["edge"],origin))
        goal=read(E23/songs[k]["snapshot"])["words"]
        paths=result["diagnostic"]["baseline"]
        summary[k]=dict(
            ownershipMatches=sum(q["observations"]==[g["occurrenceIds"] for g in p["phoneticPath"]["groups"]] and
                                 q["route"]["kind"]==p["phoneticPath"]["source"] for q,p in zip(paths,data["words"])),
            baseline=compare_sets(normalized_native(result,"baseline"),active),
            strict=compare_sets(normalized_native(result,"accepted"),resolved),
            display=compare_display(result["words"],shifted_projection(goal,origin)))
        print(k,{name:{f:v for f,v in value.items() if not f.startswith("example")}
                 if isinstance(value,dict) else value for name,value in summary[k].items()},flush=True)
        save(OUT/"archive-parity.json",dict(build=build,cases=summary))
    return summary


def python_decode(words,w,variants,preferred=None):
    bounds=np.array([[p["startSample"],p["endSample"]] for p in words])
    if preferred is None:
        preferred=[route_for(l,w,a,b,lim)[0]["kind"] for l,(a,b,lim) in
                   zip(variants,bounds_for(bounds,w.rate,w.frames))]
    catalogs=[word_catalog(w,l,a,b,lim,k) for l,(a,b,lim),k in
              zip(variants,bounds_for(bounds,w.rate,w.frames),preferred)]
    path,_=solve(catalogs,bounds,w,3)
    contested={(r[side+"Word"],r[side+"Group"]) for r in relation_index(path,bounds,w)
               if r["status"] in {"competing-claim","shared-coarticulation-hypothesis"}
               for side in ("left","right")}
    out=[]
    for i,(p,src) in enumerate(zip(path,words)):
        a,b=bounds[i]
        edges=edge_eligibility(p,(a,b),w,contested,i)
        groups=group_data(p,edges,0,w)
        out.append(dict(id=i,text=src["text"],publishedWord=dict(startSample=a,endSample=b,manualLock=src["locked"]),
                        phoneticPath=dict(source=p.route["kind"],text=p.route.get("text"),groups=groups),
                        landmarks=edges,presentation=presentation(a,b,groups,edges,w.rate),
                        resolution="partial-sound-group",language=src["language"]))
    return out,preferred


def python_fresh(pcm,rate,words,acoustic,overlay,diagnostic=None):
    if diagnostic is None:
        t,x,_=measure(pcm,rate)
        p=direct(x)
        z=Model()(x,p)
    else:
        x=np.array(diagnostic["features"],dtype="f").reshape(-1,94)
        p=np.array(diagnostic["e9"],dtype="f").reshape(-1,5)
        z=np.array(diagnostic["e10"],dtype="f").reshape(-1,6)
        t=np.arange(len(x),dtype=np.int64)*round(rate*0.0025)
    row=make_row(dict(x=x,p=p,z=z,a=adaptive(x,p,z),t=t,sr=rate,frames=len(pcm)))
    data,e=analyse(row,acoustic)
    window=Window(data["candidates"],rate,len(pcm),
        Evidence(t,x,p,e["coherence"],e["curves"],e["scores"],e["restart"]))
    values=overlay.candidates(window.items,row,e["curves"],"fresh",0,"lead")
    scores=temporal_scores(overlay,values)
    alternate=window_with(window,scores)
    variants=[routes(q["recognised"] or q["text"],q["supplied"]) if q["language"]=="en-US" else []
              for q in words]
    base,selection=python_decode(words,window,variants)
    trial,_=python_decode(words,alternate,variants,preferred=selection)
    active,_,_=resolve(base,trial,alternate,0,"additive")
    glyphs=clusters_for(q["text"] for q in words)
    display=[synthesise(published_view(w,a,alternate,0),w,0,glyphs) for w,a in zip(base,active)]
    obs=[observation(u,scores) for u in data["candidates"]]
    return (out_summary(base,trial,active,display,obs,data),row_input(x,p,z,rate,int(t[1]),len(pcm),words))


def out_summary(base,trial,active,display,observations,data):
    return dict(baseline=python_sets(base,0),temporal=python_sets(trial,0),
                accepted=[{role_tuple(e) for e in d.values()} for d in active],words=display,
                observations=observations,openStarts=data["openStarts"],openReleases=data["openReleases"],
                restartSamples=data["restartSamples"])


def compare_fresh(result,reference):
    d=result["diagnostic"]
    def key(o):
        return o["span"]["start"],o["span"]["end"],tuple(o["sources"])
    native={key(o):o for o in d["observations"]}
    python={key(o):o for o in reference["observations"]}
    both=native.keys() & python.keys()
    def maximum(field):
        return max((np.max(np.abs(np.asarray(native[k][field])-python[k][field])) for k in both),default=0)
    return dict(
        inventory=dict(native=len(native),reference=len(python),same=len(both),
                       missing=sorted(python.keys()-native.keys())[:5],extra=sorted(native.keys()-python.keys())[:5],
                       selectedDifferences=sum(native[k]["selected"]!=python[k]["selected"] for k in both),
                       scoreMax=maximum("score"),familyMax=maximum("family"),temporalMax=maximum("temporal")),
        independent={k:d[k]==reference[k] for k in ("openStarts","openReleases","restartSamples")},
        **{k:compare_sets(normalized_native(result,k),reference[k]) for k in ("baseline","temporal","accepted")},
        display=compare_display(result["words"],reference["words"]))


def fresh(acoustic,overlay):
    fixture=E23/"studio-fixture"
    mix=fixture/"Pilot performance.wav"
    stem=fixture/"Pilot performance (Vocals).wav"
    source=read(mix.with_suffix(".words.json"))
    sources=[("studio-48k",mix,stem,source)]
    # A real sung passage at 44.1 kHz from the same user-supplied performance,
    # exported with FFmpeg outside the measured path.
    converted=[]
    for name in (mix,stem):
        target=OUT/(name.stem+" 44k.wav")
        subprocess.run(["ffmpeg","-v","error","-y","-i",str(name),"-ar","44100","-c:a","pcm_s24le",str(target)],check=True)
        converted.append(target)
    sources.append(("studio-44k",*converted,source))
    tracks=read(R/"corpora/suno-sources.json")["songs"]
    track=next(t for t in tracks if t["song"]=="Single File")
    rate=48000
    origin=34*rate
    length=8*rate
    clocked=OUT/"clocked.wav"
    clocked_stem=OUT/"clocked-lead.wav"
    for src,dst in [(track["master"]["path"],clocked),(R/"derived/registered/Single File/lead.wav",clocked_stem)]:
        pcm,r=sf.read(src,start=origin,frames=length,dtype="float32")
        assert r==rate
        sf.write(dst,pcm,r,subtype="PCM_24")
    clocked_words=[dict(w,start=w["start"]-34,end=w["end"]-34) for w in read(E23/"reference-words.json")["07"]
                   if 34<=w["start"]<w["end"]<=42]
    sources += [("clocked-48k",clocked,clocked_stem,clocked_words),
                ("clocked-mix-48k",clocked,None,clocked_words),
                ("studio-mix-44k",converted[0],None,source)]
    summary={}
    build=dict(helper=digest(BIN),ownership=digest(OUT/"ownership.json"),
               spectral=digest(E23/"private-weights.json"),espeak=digest(Path(ESPEAK)))
    for label,mix,stem,source in sources:
        sound,rate=sf.read(stem or mix,always_2d=True,dtype="float32")
        pcm=sound.mean(axis=1)
        words=[word_input(q["text"],round(q["start"]*rate),round(q["end"]*rate)) for q in source]
        word_file=OUT/f"{label}-words.json"
        save(word_file,[dict(q,start=q["startSample"]/rate,end=q["endSample"]/rate) for q in words])
        options=["--voice",str(stem)] if stem else []
        result=invoke(mix,OUT/f"{label}-native.json","--weights",str(E23/"private-weights.json"),
                      "--words",str(word_file),"--diagnostic",*options)
        assert result["projection"]["source"]=="fresh-native" and not result["cacheHit"]
        same,vector=python_fresh(pcm,rate,words,acoustic,overlay,result["diagnostic"])
        own=compare_fresh(result["projection"],same)
        python,other=python_fresh(pcm,rate,words,acoustic,overlay)
        all_audio=compare_fresh(result["projection"],python)
        independent=replay(other,OUT/f"{label}-python-features.json")
        python_kernel=compare_fresh(independent,python)
        summary[label]=dict(rate=rate,sameNativeFeatures=own,audioToDisplay=all_audio,
                            samePythonFeatures=python_kernel,seconds=result["seconds"],
                            audioSHA256=digest(mix),voiceSHA256=digest(stem) if stem else None,
                            profile=dict(rate=rate,inputRate=result["projection"]["inputRate"],
                                         lane=result["analysis"]["lane"]))
        print(label, {k:all_audio[k] for k in ("inventory","accepted","display")},flush=True)
        save(OUT/"fresh-parity.json",dict(build=build,cases=summary))
    return summary


if __name__=="__main__":
    if sys.argv[1]=="archive":
        archive(Overlay())
    elif sys.argv[1]=="fresh":
        fresh(Models(),Overlay())
