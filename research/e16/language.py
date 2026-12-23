"""Read-only contextual alternatives after acoustic decoding and evaluation."""
import sys
from pathlib import Path
from collections import Counter
import numpy as np
from sound_inputs import W,R,read,save
from sound_decode import words,ctc,reconstruct
from sound_score import lcs
from lexical import split_token


def recurrence(out):
    original=read(R/'runs/e10/chant.json')
    # Search after the last estimated line using a 25 ms pooled acoustic trajectory.
    with np.load(out/'passages/chant.npz') as data:
        x=np.c_[data['attributes'],data['coherence']]
    x=x.reshape(-1,10,x.shape[1]).mean(1)
    sr=original['rate']
    origin=289*sr
    traces=[]
    for entry in original['performed']:
        if not entry['span']:
            continue
        a,b=[round((s-origin)/(.025*sr)) for s in entry['span']]
        z=x[a:b]
        traces.append(z)
    def distance(u,v):
        v=np.vstack([np.interp(np.linspace(0,len(v)-1,len(u)),np.arange(len(v)),w) for w in v.T]).T
        return float(np.mean(abs(u-v)))
    hits=[]
    for j in range(b,len(x)-len(z)+1):
        segment=x[j:j+len(z)]
        errors=[distance(t,segment) for t in traces]
        hits.append(dict(span=[origin+j*1200,origin+(j+len(z))*1200],errors=errors))
    best=min(hits,key=lambda v:v['errors'][-1])
    return dict(reference='E10 chant last line confirmed repeated, second time unresolved',
        best=best,medianError=float(np.median([h['errors'][-1] for h in hits])),
        cuts=[origin+s for s in read(out/'controls.json')['passages']['chant']['attacks']['state']
              if best['span'][0]<=s+origin<best['span'][1]],rate=sr,
        status='window hypothesis only',alternatives=hits)


def main(out):
    clips=read(out/'occurrences.json')
    vocab=read(W/'vocab.json')
    phrases=read(W/'phrases.json')
    details={}
    counts=Counter()
    report={k:Counter() for k in ('word','contextual','reconstruction','alternative')}
    for k,r in clips.items():
        with np.load(W/f'{k}.npz') as f:
            tokens=ctc(f['lp'],vocab)
        sheet=words(' '.join(read(W/(r['recording']+'.json'))))
        u=r['units']
        hypothesis=reconstruct(tokens,u,r['rate'],sheet)
        split=[]
        for w in hypothesis['words']:
            w['options']=split_token(w,sheet,u,r['rate'])
            for option in w['options']:
                option['basis']='character fit and internal state changes'
            split.extend(w['options'][0]['tokens'] if w['options'] else [w['reconstruction']])
            counts.update(repeated=int(w['possibleRepeat']),fragment=int(w['possibleFragment']),
                          split=int(bool(w['options'])),unsupported=int(not w['support']))
        counts.update(skips=len(hypothesis['possibleSkips']),unlinked=len(hypothesis['unlinked']))
        details[k]=hypothesis
        if k in phrases:
            ref=phrases[k].split()
            for col in report:
                seq=split if col=='alternative' else [w[col] for w in hypothesis['words']]
                report[col].update(reference=len(ref),output=len(seq),ordered=lcs(ref,seq),
                    complete=int(any(seq[i:i+len(ref)]==ref for i in range(len(seq)))))
    save(out/'language.json',dict(phrases=len(phrases),scores=report,counts=counts,clips=details,
                                  recurrence=recurrence(out)))


if __name__=='__main__':
    main(Path(sys.argv[1]))
