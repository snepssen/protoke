#!/usr/bin/env python3
"""Extend measured Voice Forge token intervals with deterministic, labelled PCM edits."""
import argparse
import json
from pathlib import Path

import numpy as np

from make_performance_fixtures import read_wav, write_wav


def build(output, pcm, reference, selected, gain=1.0):
    result = np.copy(pcm).astype(float)
    rate = reference["sampleRate"]
    added = 0
    edits = []
    for token, count in sorted(selected,key=lambda item:item[0]["start"]):
        a = token["start"] + (token["end"]-token["start"])//3
        b = a + (token["end"]-token["start"])//3
        assert b>a
        # Repeat cycles with a short overlap at each join. The source-token
        # boundaries are synthesis markers and remain approximate acoustically.
        fragment = pcm[a:b].astype(float) * gain
        overlap = max(1,min(rate//400,len(fragment)//4))
        extended = fragment.copy()
        blend = np.linspace(0,1,overlap)
        for _ in range(count):
            extended[-overlap:] = (1-blend)*extended[-overlap:] + blend*fragment[:overlap]
            extended = np.concatenate((extended,fragment[overlap:]))
        result = np.concatenate((result[:a+added],extended,result[b+added:]))
        added += len(extended)-(b-a)
        edits.append({"symbol":token["ipa"],"sourceStart":a,"sourceEnd":b,"copiesInserted":count,
                      "overlapSamples":overlap,"gain":gain,"addedSamples":len(extended)-(b-a)})
    def warp(position):
        return position+sum(e["addedSamples"] for e in edits if e["sourceEnd"]<=position)
    annotations = [{**t,"start":warp(t["start"]),"end":warp(t["end"]),"synthesisToleranceSamples":512}
                   for t in reference["tokens"]]
    output.mkdir()
    write_wav(output/"fixture.wav",rate,result)
    (output/"transform.json").write_text(json.dumps({"rate":rate,"sampleCount":len(result),"edits":edits,
        "clock":"synthesis-side token boundaries with propagated PCM edits", "tokens":annotations,
        "words":[{**t,"start":warp(t["start"]),"end":warp(t["end"])} for t in reference["words"]]},ensure_ascii=False,indent=2))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for key in ("speech","reference","output"):
        parser.add_argument(f"--{key}",type=Path,required=True)
    args=parser.parse_args()
    pcm,rate=read_wav(args.speech)
    ref=json.loads(args.reference.read_bytes())
    if rate!=ref["sampleRate"] or len(pcm)!=ref["sampleCount"]:
        raise ValueError("The synthesis file and phoneme manifest differ.")
    candidates={}
    for label, phones in (("long-vowels",set("aeiouɑæɛəɔʊʌ")),("long-fricatives",set("fsʃθ")),("long-nasals",set("mnŋ"))):
        tokens=[t for t in ref["tokens"] if t["ipa"] in phones and t["end"]-t["start"]>=rate*.06]
        if tokens:
            candidates[label]=sorted(tokens,key=lambda token: token["end"]-token["start"],reverse=True)[:2]
    args.output.mkdir()
    for label,tokens in candidates.items():
        build(args.output/label,pcm,ref,[(t,15) for t in tokens])
    build(args.output/"synthesis-control",pcm,ref,[])


if __name__=="__main__":
    main()
