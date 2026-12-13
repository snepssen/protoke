#!/usr/bin/env python3
"""Ablate bounded spectral-envelope retrieval for variable-rate vocal chops."""
import argparse
import json
from pathlib import Path

import numpy as np

from benchmark_phonetics import read_pcm
from benchmark_performance import occurrence_scores


def envelope(signal):
    hop, size = 80, 320
    blocks = np.lib.stride_tricks.sliding_window_view(np.pad(signal,(size//2,size//2)),size)[::hop]
    power = abs(np.fft.rfft(blocks*np.hanning(size)))**2
    edges = np.unique((np.geomspace(2,155,25)).astype(int))
    logbands = np.log(np.add.reduceat(power,edges,axis=1)[:,:-1]+1e-5)
    centered=logbands-logbands.mean(axis=1,keepdims=True)
    return centered / np.maximum(np.linalg.norm(centered,axis=1,keepdims=True),1e-6)


def candidate_events(report, features):
    events = report["performance"]["events"]
    base = [e for e in events if e["kind"] == "matched" and e["unit"] == "word"]
    taken = np.zeros(len(features), bool)
    for event in base:
        a,b = (round(event["span"][k]/80) for k in ("start","end"))
        taken[max(a,0):b] = True
    discovered = []
    for event in base:
        start,end = (round(event["span"][k]/80) for k in ("start","end"))
        if end-start < 23 or start < 0 or end >= len(features):
            continue
        nearby = []
        for seed in (features[start:start+16], features[end-16:end]):
            for length in (13,16,20):
                sampled = seed[np.rint(np.linspace(0,len(seed)-1,length)).astype(int)]
                for pos in range(max(0,start-140),min(len(features)-length,end+140)):
                    if taken[pos:pos+length].sum() > 2:
                        continue
                    clip = features[pos:pos+length]
                    score = max(float(np.einsum('ij,ij->',clip,np.roll(sampled,shift,axis=1))/length) for shift in (-1,0,1))
                    if score >= 0.965:
                        nearby.append((score,pos,length))
        selected = []
        for score,pos,length in sorted(nearby,reverse=True):
            if any(abs(q-pos)<14 for _,q,_ in selected):
                continue
            selected.append((score,pos,length))
        # A family needs two separated acoustic hits. Identity still needs the source
        # token and is evaluated only against known annotated transformations.
        if len(selected) < 2: continue
        for score,pos,length in selected[:5]:
            discovered.append({"id":f"spectral:{pos}","kind":"repeated","unit":"fragment",
                "sourceWordIDs":event["sourceWordIDs"],"span":{"start":pos*80,"end":(pos+length)*80},"similarity":score})
    return discovered


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reports",type=Path,required=True)
    parser.add_argument("case",nargs="+",type=Path)
    args = parser.parse_args()
    results={}
    for case in args.case:
        context=json.loads((case/"context.json").read_bytes()); annotation=json.loads((case/"annotation.json").read_bytes())
        report=json.loads((args.reports/case.name/"duration.json").read_bytes())
        if report["sampleRate"] != 16000: raise ValueError("Prototype uses a 16 kHz clock.")
        detected=candidate_events(report,envelope(read_pcm(context["audio"])))
        results[case.name]={"baseline":occurrence_scores(annotation,report["performance"])["repeated"],
                            "prototype":occurrence_scores(annotation,{"events":detected,"words":[]})["repeated"],"candidates":detected}
    print(json.dumps(results,indent=2))


if __name__ == "__main__":
    main()
