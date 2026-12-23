"""Known-phone singing test with symmetric shifts and real cached ASR anchors."""
from collections import Counter, defaultdict
from pathlib import Path
import os
import resource
import sys
import time
import numpy as np
from sound_inputs import R, read, save

# The held NUS audio and native predictions are in the original run cache.
os.environ['E10_DIR'] = str(R/'runs/e10')
from acoustics18 import Models, analyse as acoustic
from continuity import Model, direct, inputs, measure
from edges import adaptive
from groups19 import Evidence, Window, analyse, strict, group_options, joint, anchor_for, restrict
from internal18 import ref_groups
from lattice18 import routes
from recovery import refs
from states import make_row

CONDITIONS = {'reference':0, 'early20':-20, 'late20':20, 'early60':-60, 'late60':60,
              'early100':-100, 'late100':100, 'predicted':None}
METHODS = ('uniform','A','Bforward','Bbackward','Bjoint','Bagreement')


def aggregate(items, method):
    errors = []
    both = []
    by_family = defaultdict(Counter)
    n = 0
    accepted = 0
    for v in items:
        ref = v['reference']
        path = v[method]
        covered = None not in path
        accepted += covered
        count = by_family[v['family']]
        count['groups'] += 1
        count['predictedGroups'] += covered
        if covered:
            delta = [abs(a-b)*1000/v['rate'] for a,b in zip(ref,path)]
            count['both30'] += max(delta)<=30
            both.append(max(delta))
        for i,k in enumerate(('internalStart','internalEnd')):
            if not v[k]:
                continue
            n += 1
            count['referenceEdges'] += 1
            if path[i] is not None:
                error = abs(path[i]-ref[i])*1000/v['rate']
                errors.append(error)
                count['predictedEdges'] += 1
                count['hit30'] += error<=30
    return dict(referenceEdges=n,predictedEdges=len(errors),abstentions=n-len(errors),
           coverage=len(errors)/max(1,n),medianMs=float(np.median(errors)) if errors else None,
           edges={ms:dict(hits=int((np.array(errors)<=ms).sum()),
                          precision=sum(x<=ms for x in errors)/max(1,len(errors)),
                          recall=sum(x<=ms for x in errors)/max(1,n)) for ms in (20,30,50)},
           referenceGroups=len(items),predictedGroups=accepted,
           groups={ms:dict(bothHits=sum(x<=ms for x in both),
                            precision=sum(x<=ms for x in both)/max(1,accepted),
                            recall=sum(x<=ms for x in both)/max(1,len(items))) for ms in (20,30,50)},
           byFamily=by_family)



def phrase_probes(c,window):
    """Known family sequences between natural pauses. This is an oracle-identity test."""
    parts,group = [],[]
    for a,b,phone in c.events:
        if phone in ('sil','sp','pau') or a<0 or b>len(c.x):
            if group:
                parts.append(group)
                group = []
            continue
        group.append((a/c.sr,b/c.sr,phone))
    if group:
        parts.append(group)
    outputs = []
    for part in parts:
        gold = ref_groups(part,c.sr)
        if not 3<=len(gold)<=6 or any(q[0]=='unknown' for q in gold):
            continue
        groups = [(kind,()) for kind,_,_ in gold]
        for ms in (-60,0,60):
            a = max(0,gold[0][1]+round(ms*c.sr/1000))
            b = min(window.frames,gold[-1][2]+round(ms*c.sr/1000))
            if b-a<.08*c.sr:
                continue
            options = group_options(groups,window,a,b)
            anchor = anchor_for(options,a,b)
            _, free = joint(groups,options,c.sr)
            _, held = joint(groups,restrict(options,anchor,c.sr),c.sr)
            ai,value = anchor
            outputs.append(dict(clip=c.name,rate=c.sr,shiftMs=ms,reference=gold,anchorIndex=ai,
                anchorHit=None if ai is None else max(abs(value[k]-p) for k,p in
                    zip(('start','end'),gold[ai][1:]))<=.03*c.sr,
                free=[[q['start'],q['end']] for q in free],
                anchored=[[q['start'],q['end']] for q in held]))
        if len(outputs)>=6:
            break
    return outputs


def anchor_summary(cases):
    active = [r for r in cases if r['anchorIndex'] is not None]
    result = dict(phraseShifts=len(cases),activeAnchors=len(active),correctAnchors=sum(r['anchorHit'] for r in active))
    for mode in ('free','anchored'):
        n = h = attempted = 0
        for r in active:
            for i,(ref,p) in enumerate(zip(r['reference'],r[mode])):
                if i==r['anchorIndex'] or abs(i-r['anchorIndex'])!=1:
                    continue
                n += 1
                if p[0] is not None:
                    attempted += 1
                    h += max(abs(p[0]-ref[1]),abs(p[1]-ref[2]))<=.03*r['rate']
        result[mode] = dict(neighbourGroups=n,predicted=attempted,both30=h)
    return result


def main(out):
    begin = time.perf_counter()
    models = Models()
    continuity = Model()
    cached = defaultdict(list)
    for row in read(R/'runs/e12/replay/links.json'):
        if row['mode']=='native':
            cached[row['clip']].append(row)
    result = []
    phrase_cases = []
    counts = Counter()
    fixture_dir = out/'nus'
    fixture_dir.mkdir()
    for c in inputs('hold'):
        references = list(refs(c))
        t,x,_ = measure(c.x,c.sr)
        p = direct(x)
        z = continuity(x,p)
        row = make_row(dict(t=t,x=x,p=p,z=z,a=adaptive(x,p,z),sr=c.sr,frames=len(c.x)))
        prev, data = acoustic(row,models)
        e = Evidence(t,x,p,data['coherence'],data['curves'],data['scores'],data['restart'])
        window = Window(prev['candidates'],c.sr,len(c.x),e)
        phrase_cases.extend(phrase_probes(c,window))
        if not references:
            continue
        fixture = c.name.replace('/','-').replace(':','-')
        np.savez_compressed(fixture_dir/f'{fixture}.npz',t=t,x=x,coherence=data['coherence'],
                            state=data['state'],restart=data['restart'])
        priors = cached[c.name]
        assert len(references)==len(priors), c.name
        for word_id,((word,seq),cached_native) in enumerate(zip(references,priors)):
            assert word == cached_native['word']
            targets = ref_groups(seq,c.sr)
            canonical = routes(word.replace('|',''))[0]['groups']
            counts['lookupWords'] += 1
            if len(targets)<2 or [r[0] for r in targets] != [q[0] for q in canonical]:
                counts['incompatible'] += 1
                continue
            counts['compatible'] += 1
            a0,b0 = targets[0][1],targets[-1][2]
            for condition,delta in CONDITIONS.items():
                if delta is None:
                    prior = cached_native['prior']
                    if not prior:
                        counts['predictedMissing'] += 1
                        continue
                    a,b = [round(prior[k]*c.sr) for k in ('start','end')]
                else:
                    a,b = a0+round(delta*c.sr/1000), b0+round(delta*c.sr/1000)
                a,b=max(0,a),min(window.frames,b)
                if b-a < .03*c.sr:
                    counts[f'{condition}Unusable'] += 1
                    continue
                _, strict_path = strict(canonical,window,a,b)
                varied = analyse(canonical,window,a,b)
                bands = np.linspace(a,b,len(targets)+1).round().astype(int)
                for j,(family,l,h) in enumerate(targets):
                    one = dict(fixture=fixture, clip=c.name, word=word, wordId=word_id,
                               family=family, rate=c.sr, condition=condition, outer=[a,b],
                               internalStart=j>0, internalEnd=j<len(targets)-1, reference=[l,h],
                               uniform=[bands[j],bands[j+1]],
                               A=[strict_path[j]['start'],strict_path[j]['end']],
                               anchorIndex=varied['anchorIndex'])
                    for method in ('forward','backward','joint','agreement'):
                        unit = varied[method][j]
                        one['B'+method] = [unit['start'],unit['end']]
                    result.append(one)
    by_condition = {}
    for condition in CONDITIONS:
        selected = [u for u in result if u['condition']==condition]
        by_condition[condition] = {m:aggregate(selected,m) for m in METHODS}
    oracle = by_condition['reference']
    assert [oracle['A']['referenceEdges'], oracle['A']['predictedEdges'],
            oracle['A']['edges'][30]['hits'], oracle['uniform']['edges'][30]['hits']]==[48,31,26,12]
    assert by_condition['early60']['A']['edges'][30]['hits']==8
    assert by_condition['late60']['A']['edges'][30]['hits']==17
    save(out/'internal.json',dict(coverage=counts, byCondition=by_condition, rows=result,
                                  phraseAnchorProbe=anchor_summary(phrase_cases)))
    save(out/'landmarks.json',phrase_cases)
    save(out/'internal-cost.json',dict(seconds=time.perf_counter()-begin,
                                       peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Internal timing',dict(counts),flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
