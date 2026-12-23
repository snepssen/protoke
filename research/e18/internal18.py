"""Measure group boundaries on independent phone-labelled singing, with known word bounds."""
from collections import Counter
import os
from pathlib import Path
import sys
import time
import numpy as np
os.environ["E10_DIR"] = str(Path(os.environ["PROTOKE_RESEARCH_ROOT"]) / "runs/e10")
from acoustics18 import Models, analyse
from align18 import AcousticWindow
from continuity import Model, direct, inputs, measure
from edges import adaptive
from lattice18 import group_alignment, routes
from recovery import refs
from samples import VOWELS, FRIC
from sound_inputs import save, read, R
from states import make_row

VOWEL_MAP = {p:'vowel' for p in VOWELS}
NASAL = {'m','n','ng'}
STOP = set('p t k b d g dx q'.split())


def ref_groups(phones, rate):
    out = []
    for a,b,p in phones:
        key = ('vowel' if p in VOWEL_MAP else 'nasal' if p in NASAL else 'closure' if p in STOP
               else 'noise' if p in FRIC or p in {'ch','jh'} else 'unknown')
        low,high = round(a*rate),round(b*rate)
        if out and key == out[-1][0] and key != 'unknown':
            out[-1] = (key,out[-1][1],high)
        else:
            out.append((key,low,high))
    return out


def evaluate(out):
    start_time = time.perf_counter()
    model = Models()
    continuation = Model()
    items = []
    coverage = Counter()
    for c in inputs('hold'):
        word_refs = list(refs(c))
        if not word_refs:
            continue
        t,x,_ = measure(c.x,c.sr)
        p = direct(x)
        z = continuation(x,p)
        row = make_row(dict(t=t,x=x,p=p,z=z,a=adaptive(x,p,z),sr=c.sr,frames=len(c.x)))
        prev, data = analyse(row,model)
        prev['masterOffset'] = 0
        e = AcousticWindow(prev,data)
        for word, seq in word_refs:
            reference = ref_groups(seq,c.sr)
            canonical = routes(word.replace('|',''))[0]['groups']
            coverage['words'] += 1
            if len(reference)<2:
                coverage['singleGroup'] += 1
                continue
            if [r[0] for r in reference] != [q[0] for q in canonical]:
                coverage['incompatibleInventory'] += 1
                continue
            coverage['compatible'] += 1
            begin,end = reference[0][1],reference[-1][2]
            for label, shift in [('oracle',0),('late',.060),('early',-.060)]:
                a = max(0,begin+round(shift*c.sr))
                b = min(e.limit,end+round(shift*c.sr))
                if b-a < .03*c.sr:
                    continue
                span = e.nearby(a-.025*c.sr,b+.025*c.sr)
                _, groups = group_alignment(canonical,span,a,b,c.sr)
                steps = np.linspace(a,b,len(reference)+1).round().astype(int)
                for j,(f,l,h) in enumerate(reference):
                    lo,hi = groups[j]['start'],groups[j]['end']
                    items.append(dict(clip=c.name,word=word,rate=c.sr,condition=label,group=f,reference=[l,h],
                        isInternalStart=j>0,isInternalEnd=j<len(reference)-1,
                        uniform=[steps[j],steps[j+1]],lattice=[lo,hi]))
    summary = {}
    for cond in ('oracle','late','early'):
        cases = [v for v in items if v['condition']==cond]
        summary[cond] = {}
        for tag in ('uniform','lattice'):
            errors = []
            paired = []
            for r in cases:
                delta = [1000*(r[tag][i]-r['reference'][i])/r['rate'] for i,k in enumerate(
                         ('isInternalStart','isInternalEnd')) if r[k] and r[tag][i] is not None]
                errors.extend(delta)
                if delta and r['lattice'][0] is not None:
                    paired.extend(delta)
            total = sum(v['isInternalStart']+v['isInternalEnd'] for v in cases)
            summary[cond][tag] = dict(reference=total,predicted=len(errors),
                hit30=sum(abs(x)<=30 for x in errors),pairedHit30=sum(abs(x)<=30 for x in paired),
                pairedN=len(paired),medianMs=float(np.median(np.abs(errors))) if errors else None)
    save(out/'internal.json',dict(coverage=coverage,byCondition=summary,groups=items))
    save(out/'internal-cost.json',dict(seconds=time.perf_counter()-start_time))
    print('Internal group anchors',dict(coverage),flush=True)


def fused(out):
    from sound_inputs import W
    from sound_decode import ctc
    from lattice18 import token
    data = read(R/'runs/e17/candidates.json')['clips']
    previous = read(R/'runs/e17/language.json')['supportOnly']
    asr = read(W/'vocab.json')
    result = {}
    for key, row in data.items():
        candidates = row['candidates']
        with np.load(W/f'{key}.npz') as raw:
            tokens = [w for w in ctc(raw['lp'],asr) if w['start']<2400 and w['end']>0]
        found = []
        for prior in previous[key]:
            if not prior['previous']:
                continue
            for option in prior['previous']:
                ev = next((w for w in tokens if token(w['word'])==token(prior['raw']) and
                           [w['start'],w['end']]==prior['emissionMs']),None)
                if ev is None:
                    continue
                cuts = option['approximateCutsMs']
                sr = row['rate']
                left = round(max(0,ev['start'])*sr/1000)
                right = round(max(ev['end']+35,cuts[-1]+50)*sr/1000)
                seed = [left,*[round(x*sr/1000) for x in cuts],right]
                plausible = []
                for i,(word,a,b) in enumerate(zip(option['tokens'],seed,seed[1:])):
                    nearest = [v for v in candidates if abs(v['start']-a) <= .075*sr and
                               v['end'] >= b-.070*sr and v['end'] <= b+.065*sr]
                    strongest = sorted(nearest,key=lambda v:(abs(v['start']-a),-v['score']))[:6]
                    matches = [dict(id=v['id'],start=v['start'],end=v['end'],coarse=v['sound']['coarse'])
                               for v in strongest]
                    plausible.append(dict(text=word,priorSamples=[a,b],acousticCandidates=matches))
                found.append(dict(raw=prior['raw'],ctc=ev,alternative=option['tokens'],
                    acoustic=plausible,contextualOnly=True))
        result[key] = dict(raw=tokens, alternatives=found, candidateCount=len(candidates),
                           independentLayer=f'e17/candidates.json#{key}')
    assert any(q['alternative']==['sentence','has'] for q in result['T02']['alternatives'])
    save(out/'local-lattice.json',result)


if __name__ == '__main__':
    target = Path(sys.argv[1])
    fused(target)
    evaluate(target)
