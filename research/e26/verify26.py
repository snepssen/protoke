"""Summarise the E26 proof and write checksum manifests for local deliverables."""
from pathlib import Path
import re
import sys

import numpy as np
from PIL import Image, ImageDraw

from bench26 import BASE, COVER, E23, E24, E25, OUT, digest, read, save, source


def write_manifest(path, root, files):
    files = sorted({Path(p).resolve() for p in files})
    import os
    path.write_text("".join(f"{digest(p)}  {os.path.relpath(p,root)}\n" for p in files),encoding="utf-8")


def compare_wgpu():
    folder=OUT/"portable"
    checks={}
    for name,png in (("artwork",OUT/"artwork-proof/protected.png"),
                     ("flat-type",OUT/"quality/original-2160.png")):
        ref=np.asarray(Image.open(png).convert("RGB"))
        h,w=ref.shape[:2]
        raw=np.fromfile(folder/f"wgpu-{name}.bgra",np.uint8).reshape(h,w,4)[:,:,(2,1,0)]
        result=Image.fromarray(raw)
        result.save(folder/f"wgpu-{name}.png")
        errors=np.abs(raw.astype(np.int16)-ref)
        metrics=read(folder/f"wgpu-{name}.json")
        checks[name]=dict(width=w,height=h,meanRGBError=float(errors.mean()),
                          differingPixels=int(np.any(errors>0,axis=2).sum()),metrics=metrics)
    save(folder/"compare.json",checks)
    return checks


def preview_metrics():
    rows=[]
    path = OUT/"qa/preview-metrics.csv"
    if not path.is_file():
        return rows
    for line in path.read_text().splitlines():
        w,h,elapsed,unique,drawn,cpu,gpu=map(float,line.split(","))
        if int(drawn)>=90 and elapsed<=2.4:
            rows.append(dict(width=int(w),height=int(h),seconds=elapsed,uniqueFrames=int(unique),drawn=int(drawn),
                             meanDrawSubmissionMs=cpu/drawn*1000,meanGPUms=gpu/drawn*1000))
    return rows


def log_resource(log):
    content=log.read_text()
    out={}
    for label in ("maximum resident set size","peak memory footprint"):
        found=re.search(r"(\d+)\s+"+label,content)
        if found:
            out[label]=int(found.group(1))
    return out


def checks():
    compare_wgpu()
    clips=read(OUT/"clips/renders.json")
    cases={}
    for name in ("fireworks","eeps","chips","held-vowel"):
        comp=read(OUT/f"clips/{name}.json")
        name_signal="vocal.pitch" if name=="held-vowel" else "vocal.unlabelled"
        values=next(s["values"] for s in comp["signals"] if s["id"]==name_signal)
        cases[name]=dict(song=clips[name]["song"],at=clips[name]["start"],signal=name_signal,
                         points=len(values),min=min(p["value"] for p in values),max=max(p["value"] for p in values))
    assert cases["held-vowel"]["min"]<-.1
    assert min(cases[name]["max"] for name in ("fireworks","eeps","chips"))>.1
    save(OUT/"benchmarks.json",dict(full=read(OUT/"full/benchmark.json"),
         repeat=read(OUT/"benchmark-repeat/benchmark.json").get("primaryRepeat"),
         renderResource=log_resource(OUT/"full/Maybe One More – E26.log"),
         repeatResource=log_resource(OUT/"benchmark-repeat/Maybe One More – repeat.log"),
         studio=read(OUT/"studio-final/studio.json"),previewPlayback=preview_metrics(),
         artwork=read(OUT/"artwork-proof/pixel-check.json"),highResolution=read(OUT/"quality/quality.json"),
         portable=read(OUT/"portable/compare.json"),musical=read(OUT/"clips/structure.json"),signals=cases))
    print("Structured benchmark summary written")


def manifests():
    files=[COVER, E23/"full-song.json", E23/"reference-words.json",E24/"full-cold-native.json",E25/"for-posting.json"]
    files.extend([COVER.with_suffix(".performance.json")])
    for key in ("01","02","05","07","08","poor","birthday","calm"):
        row=source(key)
        paths=[Path(row["source"]),E23/row["evidence"]]
        if row.get("registeredStem"):
            stem=Path(row["registeredStem"])
            paths.extend(p for p in (stem,stem.with_name("backing.wav")) if p.exists())
        assert digest(paths[0])==row["sourceSHA256"]
        files.extend(paths)
    files.extend((E23/"studio-fixture").glob("Pilot performance*"))
    files.append(E25/"full-song/benchmark.json")
    files.append(BASE/"macos/dist/Protoke.app/Contents/MacOS/protokepilot")
    write_manifest(OUT/"inputs.sha256",OUT,[p for p in files if p.is_file()])

    result=[OUT/"Protoke-E26-arm64.zip",OUT/"benchmarks.json",OUT/"qa/preview-metrics.csv"]
    result += [OUT/n for n in ("build-final.log","release-audit.log","swift-tests.log","rust-tests.log",
                               "studio-final.log","audit-comparison.txt","app-signature.txt")]
    for name in ("full","artwork-proof","quality","comparisons","transitions","clips","studio-final","portable","benchmark-repeat"):
        folder=OUT/name
        for p in folder.iterdir():
            if p.is_file() and (p.suffix in (".json",".png",".ass",".mp4",".log",".bgra") and not p.name.endswith("-video.mp4")):
                result.append(p)
    for project in ("referenced","portable"):
        result.extend(p for p in (OUT/"studio-final"/project).iterdir() if p.name in ("Direction.json","Protoke.project.json"))
    result.extend((OUT/"gallery").glob("*.png"))
    write_manifest(OUT/"outputs.sha256",OUT,result)


def gallery():
    from bench26 import native_frame, NATIVE
    folder=OUT/"gallery"
    folder.mkdir(exist_ok=True)
    layout=Image.new("RGB",(1440,3*308),(16,19,27))
    drawer=ImageDraw.Draw(layout)
    choices=[
        ("transitions/build-drop.json",90,"01  Build"),("transitions/build-drop.json",655,"02  Drop"),
        ("clips/outro.json",185,"03  Single File, Gentle Motion"),
        ("clips/ordinary.json",152,"04  Precision Karaoke"),("clips/held-vowel.json",175,"05  Sustained movement"),
        ("clips/birthday.json",160,"06  Party Hard"),
        ("clips/eeps.json",200,"07  Bucky"),("clips/fireworks.json",252,"08  Lynn"),
        ("full/composition.json",7340,"09  Title artwork and curved visor")
    ]
    for i,(name,frame,label) in enumerate(choices):
        pic=native_frame(OUT/name,frame,NATIVE).convert("RGB")
        x,y=(i%3)*480,(i//3)*308
        layout.paste(pic.resize((472,266),Image.Resampling.LANCZOS),(x+4,y+6))
        drawer.text((x+15,y+279),label,fill=(227,231,236),font_size=21)
    layout.save(folder/"e26-scenes.png")


if __name__=="__main__":
    {"checks":checks,"manifests":manifests,"gallery":gallery}[sys.argv[1]]()
