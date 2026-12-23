"""Nonpersistent acoustic enrolment. Reference labels are used only for scoring and an oracle."""
from collections import Counter, defaultdict
from pathlib import Path
import resource
import sys
import time
import numpy as np
from sklearn.preprocessing import StandardScaler
from attributes import FAMILIES
from identity21 import E17, Features, collect, dist_map, fit, report, top
from sound_inputs import R, read, save
from states import load_rows

CAP = 12


def buffered_disjoint(a,b):
    if (a['song'],a['lane'])!=(b['song'],b['lane']):
        return True
    # Regions share the master clock even across differently cut excerpts.
    rate=a['rate']
    if b['rate']!=rate:
        ax=np.array(a['master'])/rate
        bx=np.array(b['master'])/b['rate']
        return ax[0]>=bx[1]+.080 or bx[0]>=ax[1]+.080
    x,y=a['master'],b['master']
    return x[0]>=y[1]+.080*rate or y[0]>=x[1]+.080*rate


def reference_bank(labels):
    return [dict(**s,quality=1.,source='reference exemplar oracle') for s in labels]


def raw_candidates(rows,cache):
    prior=read(E17/'candidates.json')['clips']
    out=[]
    for k,row in rows.items():
        with np.load(E17/'ownership'/f'{k}.npz') as raw:
            grid,on,off=[raw[n] for n in ('samples','onset','release')]
        for c in prior[k]['candidates']:
            if not (c['protected'] or c['status']=='selected'):
                continue
            a,b=c['start'],c['end']
            if not .032*row['sr']<=b-a<=.55*row['sr']:
                continue
            i,j=np.clip(grid.searchsorted([a,b]),0,len(grid)-1)
            fs,physical=cache[k].embed(a,b)
            out.append(dict(clip=k,song=row['song'],lane=row['lane'],id=c['id'],bounds=[a,b],
                master=[int(a+row['offset']),int(b+row['offset'])],rate=row['sr'],
                features=fs,physical=physical,prior=c['sound']['probability'],
                edges=[float(on[i]),float(off[j])],likelihood=c['score']))
    return out


def enroll(candidates,model):
    enrolled=[]
    for p,scores in zip(candidates,dist_map(model,candidates,'trajectory')):
        old,margin=top(p['prior'])
        current,_=top(scores)
        if not (old==current and p['prior'][old]>=.76 and margin>=.24 and
                scores[old]>=.66 and min(p['edges'])>=.47 and p['likelihood']>=.30):
            continue
        quality=min(float(p['prior'][old]),float(scores[old]),float(np.mean(p['edges'])))
        enrolled.append(dict(**p,family=old,quality=quality,source='automatic agreement'))
    return enrolled


def bank_for(target,entries,scaler,stratified=False):
    collected=defaultdict(list)
    for p in sorted(entries,key=lambda q:(-q['quality'],q['clip'],q['id'])):
        if p['lane']!=target['lane'] or not buffered_disjoint(p,target):
            continue
        if stratified and p['physical']['register']!=target['physical']['register']:
            continue
        group=collected[p['family']]
        if len(group)>=CAP or any(not buffered_disjoint(p,q) for q in group):
            continue
        group.append(p)
    return {f:(members,scaler.transform([p['features']['isolated'] for p in members]))
            for f,members in collected.items() if len(members)>=2}


def adapt(target,entries,general,scaler,stratified=False):
    bank=bank_for(target,entries,scaler,stratified)
    before,margin=top(general)
    use_meta={f:[dict(clip=p['clip'],id=p['id'],register=p['physical']['register'],
                            rate=p['rate'],song=p['song'],lane=p['lane'],master=p['master'])
                 for p in members] for f,(members,_) in bank.items()}
    if len(bank)<2 or before not in bank:
        return dict(prototype=before,blend=before,reason='missing comparable exemplar families',
                    comparison=use_meta,best=None,distances={},nearest=None)
    z=scaler.transform([target['features']['isolated']])[0]
    proximity={}
    nearest={}
    for f,(members,v) in bank.items():
        deltas=np.sqrt(np.minimum((v-z)**2,16.).mean(axis=1))
        order=np.argsort(deltas,kind='stable')
        proximity[f]=float(np.mean(deltas[order[:2]]))
        nearest[f]=dict(clip=members[order[0]]['clip'],id=members[order[0]]['id'],
                        master=members[order[0]]['master'],bounds=members[order[0]]['bounds'])
    classes=sorted(proximity,key=proximity.get)
    c=classes[0]
    dm=proximity[classes[1]]-proximity[c]
    proto=c if dm>=.08 and proximity[c]<=1.25 else before
    changed=proto!=before and margin<.34 and dm>=.13 and proximity[before]-proximity[c]>=.17
    return dict(prototype=proto,blend=proto if changed else before,
                reason='blend update' if changed else 'insufficient additional support',
                comparison=use_meta,best=c,distances=proximity,nearest=nearest[c])


def delta(items,method):
    return dict(corrected=sum(z['predictions']['general']!=z['family']==z['predictions'][method] for z in items),
                newErrors=sum(z['predictions']['general']==z['family']!=z['predictions'][method] for z in items),
                changed=sum(z['predictions']['general']!=z['predictions'][method] for z in items))


def summarize(items):
    return {m:dict(**report([(z['family'],z['predictions'][m]) for z in items]),**delta(items,m))
                for m in items[0]['predictions']}


def main(out):
    start=time.perf_counter()
    rows=load_rows()
    feat={k:Features(r) for k,r in rows.items()}
    material=collect(rows,feat)
    for r in material:
        r['rate']=rows[r['clip']]['sr']
    candidates=raw_candidates(rows,feat)
    songs=sorted({r['song'] for r in material})
    cases=[]
    audit={}
    enrol_sec=adapt_sec=0.
    bank_examples={}
    for song in songs:
        train=[p for p in material if p['song']!=song]
        test=[p for p in material if p['song']==song]
        model=fit(train,'trajectory')
        scaler=StandardScaler().fit([p['features']['isolated'] for p in train])
        tick=time.perf_counter()
        all_examples=enroll(candidates,model)
        owned=[p for p in all_examples if p['song']==song]
        # An unrelated bank is selected by recording identity only and uses the same gate.
        wrong_song=songs[(songs.index(song)+1)%len(songs)]
        unrelated=[p for p in all_examples if p['song']==wrong_song]
        oracle=reference_bank(test)
        enrol_sec+=time.perf_counter()-tick
        info=dict(eligibleByFamily=Counter(p['family'] for p in owned),
                  eligibleByLane=Counter(p['lane'] for p in owned),
                  eligibleByRegister=Counter(p['physical']['register'] for p in owned),
                  unrelated=wrong_song,unrelatedCandidates=len(unrelated))
        bank_examples[song]=[dict(clip=p['clip'],id=p['id'],family=p['family'],lane=p['lane'],
                                  register=p['physical']['register'],master=p['master'],
                                  quality=p['quality']) for p in owned]
        tick=time.perf_counter()
        for p in test:
            base=top(p['prior'])[0]
            alternatives={'sameSong':adapt(p,owned,p['prior'],scaler),
                          'register':adapt(p,owned,p['prior'],scaler,True),
                          'unrelated':adapt(p,unrelated,p['prior'],scaler),
                          'oracle':adapt(p,oracle,p['prior'],scaler)}
            record={k:v for k,v in p.items() if k!='features'}
            cases.append(dict(**record, profiles=alternatives,
                    predictions=dict(general=base,prototypeOnly=alternatives['sameSong']['prototype'],
                        generalPlusPerformer=alternatives['sameSong']['blend'],
                        registerBlend=alternatives['register']['blend'],
                        unrelatedBlend=alternatives['unrelated']['blend'],
                        oraclePrototype=alternatives['oracle']['prototype'],
                        oracleBlend=alternatives['oracle']['blend'])))
        adapt_sec+=time.perf_counter()-tick
        audit[song]=info
    for target in cases:
        for name in ('sameSong','register','oracle'):
            for examples in target['profiles'][name]['comparison'].values():
                assert all(buffered_disjoint(target,v) for v in examples)
    save(out/'adaptation.json',dict(total=summarize(cases),byRecording={
        k:summarize([p for p in cases if p['song']==k]) for k in songs},enrolment=audit,
        banks=bank_examples,items=cases,
        qualification='Enrolment uses no reference family or lyric. Local and oracle probes exclude overlapping '
                      'supports. Candidate IDs and annotation IDs are separate namespaces.'))
    save(out/'adaptation-cost.json',dict(seconds=time.perf_counter()-start,exemplarSeconds=enrol_sec,
        scoringSeconds=adapt_sec,peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Adaptation cases',len(cases), 'enrolled',sum(len(v) for v in bank_examples.values()),flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
