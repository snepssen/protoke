"""Summarise the machine-local Verification run and checksum deliverables."""
import os
from pathlib import Path
import re

import numpy as np
from PIL import Image

from bench27 import BASE, COVER, E25, E26, RUN, digest, read, save


def measure_coverage(path):
    img=np.asarray(Image.open(path).convert("RGBA"))
    y,x=np.nonzero((img[:,:,:3].max(axis=2)>132)&(img[:,:,3]>115))
    return dict(width=img.shape[1],height=img.shape[0],
                bounds=[int(v) for v in (x.min(),y.min(),x.max(),y.max())])


def resource(log):
    body=log.read_text()
    return {name:int(value.group(1)) for name in ("maximum resident set size","peak memory footprint")
            if (value:=re.search(r"(\d+)\s+"+name,body))}


def playback(path):
    rows=[]
    for line in path.read_text().splitlines():
        w,h,elapsed,unique,draws,cpu,gpu=map(float,line.split(","))
        if 2<=elapsed<2.1 and unique>=60:
            rows.append(dict(width=int(w),height=int(h),seconds=elapsed,unique=int(unique),
                             meanDrawSubmissionMs=cpu/draws*1000,meanGPUms=gpu/draws*1000))
    return rows


def manifest(path, files):
    paths=sorted({Path(p).resolve() for p in files})
    path.write_text("".join(f"{digest(p)}  {os.path.relpath(p,RUN)}\n" for p in paths))


def main():
    summary={}
    for part in ("full/benchmark.json","proof/frame-checks.json","visuals/geometry.json","paired/comparison.json",
                 "reading/reading.json","pitch/pitch.json","studio-final/studio.json","clips/clips.json","supplement/scenes.json"):
        summary[part]=read(RUN/part)
    summary["footprint"]={"flat":measure_coverage(E25/"visuals/flat-rest.png"),
                          "curved":measure_coverage(RUN/"visuals/neutral-1080.png")}
    summary["resource"]={p.stem:resource(p) for p in [* (RUN/"full").glob("*.log"), * (RUN/"paired").glob("*.log")]}
    summary["halfSpeedPreview"]=playback(RUN/"qa/verified-preview.csv")
    summary["normalPreview"]=playback(RUN/"qa/playback.csv")
    images=[np.asarray(Image.open(p).convert("RGB")).astype(np.int16)
            for p in (RUN/"proof/two-line.png",RUN/"portable/wgpu-artwork.png")]
    error=np.abs(images[0]-images[1])
    summary["flatWGPU"]={"meanRGBError":float(error.mean()),"differentPixels":int(np.any(error>0,axis=2).sum()),
                         "metrics":read(RUN/"portable/wgpu-artwork.json")}
    assert summary["flatWGPU"]["meanRGBError"]==0
    save(RUN/"benchmarks.json",summary)
    outputs=[RUN/name for name in ("Protoke-E27-arm64.zip","benchmarks.json","app-signature.txt",
                                  "build-final.log","release-audit.log","swift-tests.log",
                                  "rust-tests.log","studio-final.log","qa/playback.csv","qa/verified-preview.csv")]
    for directory in ("full","baseline","proof","visuals","paired","reading","pitch","studio-final","clips","supplement","portable"):
        outputs.extend(p for p in (RUN/directory).iterdir() if p.is_file()
                      and (p.suffix in (".ass",".mp4",".png",".json",".log",".txt") and not p.name.endswith("-video.mp4")))
    for mode in ("portable","referenced"):
        outputs.extend(p for p in (RUN/"studio-final"/mode).iterdir() if p.name in ("Direction.json","Protoke.project.json"))
    manifest(RUN/"outputs.sha256",outputs)
    manifest(RUN/"inputs.sha256",[COVER,COVER.with_suffix(".performance.json"),E25/"for-posting.json",
                                 E26/"outputs.sha256",E26/"full/artwork.json",
                                 BASE/"macos/dist/Protoke.app/Contents/MacOS/protokepilot"])
    print(len(outputs),"local artifacts recorded")


if __name__=="__main__":
    main()
