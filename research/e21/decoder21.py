"""Inject temporary family alternatives into E20 without editing independent evidence."""
from collections import Counter, defaultdict
from pathlib import Path
import os
import resource
import sys
import tempfile
import time
import numpy as np
from sklearn.preprocessing import StandardScaler
from sound_inputs import R,save,read
os.environ['E10_DIR']=str(R/'runs/e10')
from acoustics18 import Models, analyse as acoustic
from adapt21 import adapt, enroll
from attributes import FAMILIES, centre
from confidence21 import bins, replay, risk
from continuity import Model,direct,inputs,measure
from decoder20 import CandidatePath,edge_eligibility
from edges import adaptive as adaptive_edges
from groups19 import Evidence, Window, analyse as group_analysis, group_options
from identity21 import Features,collect,dist_map,fit,guarded,report,top
from internal20 import metrics
from lattice18 import routes
import song20
from states import load_rows,make_row

MODES=('E20','temporal','performer','combined')
E20=R/'runs/e20'


class Overlay:
    def __init__(self):
        known=load_rows()
        refs=collect(known,{k:Features(r) for k,r in known.items()})
        self.isolated=fit(refs,'isolated')
        self.trajectory=fit(refs,'trajectory')
        self.context=fit(refs,'context')
        self.scaler=StandardScaler().fit([r['features']['isolated'] for r in refs])
        self.cost=Counter()

    def candidates(self,items,row,curves,owner,origin,lane):
        now=time.perf_counter()
        sampler=Features(row)
        result=[]
        for u in items:
            a,b=u['start'],u['end']
            i,j=np.clip(row['t'].searchsorted([a,b]),0,len(row['t'])-1)
            fs,physical=sampler.embed(a,b)
            result.append(dict(song=owner,clip=owner,lane=lane,rate=row['sr'],id=u['id'],
                bounds=[a,b],master=[a+origin,b+origin],features=fs,physical=physical,
                prior=dict(u['sound']['probability']),edges=[float(curves[i,0]),float(curves[j,1])],
                likelihood=u['score'],nominate=bool(u.get('selected',False) and
                    .032*row['sr']<=b-a<=.55*row['sr'])))
        self.cost['features']+=time.perf_counter()-now
        return result

    def overlays(self,values,others=()):
        start=time.perf_counter()
        current=[p for p in values if p['nominate']]
        bank=enroll(current+list(others),self.trajectory)
        self.cost['enrol']+=time.perf_counter()-start
        t=time.perf_counter()
        short=dist_map(self.isolated,values,'isolated')
        context=dist_map(self.context,values,'context')
        self.cost['classify']+=time.perf_counter()-t
        t=time.perf_counter()
        modes={m:{} for m in MODES}
        additions=[]
        def prototype(u,p,formula):
            d=adapt(u,bank,p,self.scaler,stratified=True)
            result=dict(p)
            chosen=d['blend']
            old,_=top(p)
            if chosen!=old:
                # A temporary comparison. Scores have no calibrated probability meaning.
                result[chosen]=max(.56,result[old]+.04)
                additions.append(dict(id=u['id'],variant=formula,old=old,proposed=chosen,
                                nearest=d['nearest'],distance=d['distances']))
            return result
        for u,a,b in zip(values,short,context):
            q=u['prior']
            temporal=guarded(q,a,b)
            modes['E20'][u['id']]=q
            modes['temporal'][u['id']]=temporal
            modes['performer'][u['id']]=prototype(u,q,'performer')
            modes['combined'][u['id']]=prototype(u,temporal,'combined')
        self.cost['adapt']+=time.perf_counter()-t
        return modes,dict(enrolled=Counter(u['family'] for u in bank),adapted=additions)


def window_with(source,scores):
    # Shared IDs and clocks stay identical. Make a separate acoustic-score view.
    items=[dict(u,sound=dict(u['sound'],probability=scores[u['id']])) for u in source.items]
    return Window(items,source.rate,source.frames,source.evidence)


def song_probe(out,overlay):
    from audit20 import window_for
    before=read(E20/'adaptive.json')
    options={}
    changes={}
    stages={}
    t=time.perf_counter()
    for k,data in before['clips'].items():
        observed,w=window_for(k)
        if 'lane' in observed:
            assert observed['lane']=='lead'
        row=dict(x=w.evidence.x,t=w.evidence.t,p=w.evidence.p,sr=w.rate)
        cand=overlay.candidates(w.items,row,w.evidence.curves,k,data['excerptOriginSample'],'lead')
        modes,info=overlay.overlays(cand)
        options[k]=(observed,w,modes)
        changes[k]=dict(
             n=len(cand), temporalChanged=sum(modes['temporal'][u['id']]!=u['prior'] for u in cand),
             **info)
    clock=time.perf_counter()-t
    summaries={}
    examples={}
    saved= song20.window_for
    try:
        # Reuse the E20 runner unchanged. The callback supplies a read-only score view
        # and a distinct results directory for each ablation.
        for mode in ('temporal','performer','combined'):
            t=time.perf_counter()
            def supplied(k):
                audio,source,modes=options[k]
                return audio,window_with(source,modes[mode])
            song20.window_for=supplied
            with tempfile.TemporaryDirectory(prefix='e21-variant-',dir=out) as folder:
                song20.main(Path(folder))
                result=read(Path(folder)/'adaptive.json')
            checked={}
            for k,clip in result['clips'].items():
                old=before['clips'][k]
                for key in ('recording','masterRate','excerptOriginSample','sampleFrameCount',
                            'lane','eventsReference','evidence'):
                    assert clip[key]==old[key],(k,mode,key)
                assert len(clip['words'])==len(old['words'])
                ac=Counter()
                for new,prev in zip(clip['words'],old['words']):
                    assert new['id']==prev['id'] and new['publishedWord']==prev['publishedWord']
                    if k=='07' and prev['id']==14:
                        examples[mode]=dict(E20=prev,E21=new,
                            origin=old['excerptOriginSample'],rate=old['masterRate'])
                    ng=new['phoneticPath']['groups']
                    pg=prev['phoneticPath']['groups']
                    preserve=[(q['expectedFamily'],q['expectedPhones']) for q in ng]==[
                              (q['expectedFamily'],q['expectedPhones']) for q in pg]
                    if not preserve:
                        ac['routeChanged']+=1
                        continue
                    for a,b in zip(pg,ng):
                        seen=lambda x:any(v is not None for v in x['independentlyLocalised'].values())
                        ac['sameInventoryGroups']+=1
                        ac['previouslyUnresolvedNowAssociated']+=not a['occurrenceIds'] and bool(b['occurrenceIds'])
                        ac['newlyUnresolved']+=bool(a['occurrenceIds']) and not b['occurrenceIds']
                        ac['newObservedEdgeInPreviouslyUnresolved']+=not a['occurrenceIds'] and seen(b)
                        ac['lostAcceptedGroupEdge']+=seen(a) and not seen(b)
                checked[k]=dict(**clip['coverage'],**ac,
                    totalRenderedGroups=sum(len(u['phoneticPath']['groups']) for u in clip['words']),
                    missingExpectedGroups=sum(not g['occurrenceIds'] for u in clip['words']
                                              for g in u['phoneticPath']['groups']))
            total=Counter()
            for v in checked.values():
                total.update(v)
            summaries[mode]=dict(songs=checked,total=total)
            stages[mode]=time.perf_counter()-t
    finally:
        song20.window_for=saved
    existing=Counter(before['totals'])
    existing['missingExpectedGroups']=sum(not g['occurrenceIds'] for v in before['clips'].values()
                                   for u in v['words'] for g in u['phoneticPath']['groups'])
    existing['totalRenderedGroups']=sum(len(u['phoneticPath']['groups']) for v in before['clips'].values()
                                        for u in v['words'])
    save(out/'decoder-songs.json',dict(frozen=existing,ablation=summaries,changes=changes,
           denseExample=examples,
           qualification='Ablations retain frozen times and candidates. Accepted counts are descriptive, '
                         'with no independent internal phone reference on these songs.'))
    return clock,stages


def local_point(w,row,co,score,group,index,axis,choice,reference,variable):
    k='start' if axis==0 else 'end'
    f='startConfidence' if axis==0 else 'endConfidence'
    s=group[k]
    if s is None:
        return None
    ids=group['occurrenceIds']
    occurrence=[w.by_id[z] for z in ids]
    confidence=group[f]
    idx=w.evidence.ix(s)
    vals=[p['sound']['probability'] for p in occurrence]
    fam=max([p.get(group['family'],0) for p in vals]+[0])
    options=[q for q in variable if set(q['occurrenceIds']).isdisjoint(ids)
             and abs(q[k]-s)>.012*w.rate]
    margin=group.get('utility',0.)-max([p['utility'] for p in options]+[-.24])
    a,b=choice['forward'][index],choice['backward'][index]
    directional=bool(a[k] is not None and b[k] is not None and
                     max(abs(a[k]-s),abs(b[k]-s))<=.010*w.rate)
    independent=score[idx,axis]
    return dict(correct=abs(s-reference)*1000/w.rate<=30,
        errorMs=abs(s-reference)*1000/w.rate,edge='onset' if axis==0 else 'release',
        existence=max(p['score'] for p in occurrence), localisation=confidence,
        continuity=float(co[idx,3]),family=fam,alternativeMargin=margin,
        directional=float(directional), independentRank=independent,
        compoundRank=.55*confidence+.45*independent,
        associationGeometry='known word only; natural competitive ownership not labelled')


def stability(points,reference,equal_n):
    y=np.array([p['correct'] for p in points])
    result={}
    for tag in ('existence','localisation','continuity','family','directional','alternativeMargin',
                'independentRank','compoundRank'):
        x=np.array([p[tag] for p in points])
        result[tag]=dict(risk=risk(x,y,reference,extra=(equal_n,)),
            reliability=bins(x,y) if 0<=min(x,default=0) and max(x,default=0)<=1 else None)
    return result


def nus_probe(out,overlay):
    net=Models()
    cont=Model()
    old=read(E20/'internal.json')
    by_clip=defaultdict(list)
    for r in old['rows']:
        by_clip[r['clip']].append(r)
    external=[]
    blocks=[]
    for c in inputs('hold'):
        sec=int(c.name.rsplit(':',1)[-1])
        if c.name not in by_clip and sec>=10:
            continue
        t,x,_=measure(c.x,c.sr)
        p=direct(x)
        z=cont(x,p)
        row=make_row(dict(x=x,t=t,p=p,z=z,a=adaptive_edges(x,p,z),sr=c.sr,frames=len(c.x)))
        observed,traces=acoustic(row,net)
        w=Window(observed['candidates'],c.sr,len(c.x),Evidence(t,x,p,traces['coherence'],
                    traces['curves'],traces['scores'],traces['restart']))
        data=overlay.candidates(w.items,row,traces['curves'],c.name.rsplit(':',1)[0],sec*c.sr,'lead')
        # A fresh labelled NUS comparison on the same initial 10 seconds per take.
        if sec<10:
            from samples import VOWELS,FRIC
            nose={'m','n','ng'}
            closure=set('p t k b d g dx q'.split())
            family=lambda f:'vowel' if f in VOWELS else ('noise' if f in FRIC else (
                       'nasal' if f in nose else ('closure' if f in closure else None)))
            fs=Features(row)
            for a,b,f in c.events:
                if a<0 or b>len(c.x) or b-a<.025*c.sr or family(f) is None:
                    continue
                features,_=fs.embed(a,b)
                legacy=dict(zip(FAMILIES,traces['scores'][centre(row,a,b)].mean(0)))
                external.append(dict(clip=c.name,family=family(f),features=features,legacy=legacy))
        blocks.append(dict(name=c.name,physical=row,window=w,data=data,traces=traces))
    shelf=defaultdict(list)
    for v in blocks:
        if v['data']:
            shelf[v['data'][0]['song']].append(v)
    params=read(out/'rank-model.json')
    results=[]
    evidence=defaultdict(list)
    adaptations={}
    for unit in blocks:
        k=unit['name']
        if k not in by_clip:
            continue
        row=unit['physical']
        a=unit['data']
        w=unit['window']
        peers=[item for v in shelf[a[0]['song']] for item in v['data']
               if v['name']!=k and item['nominate']] if a else []
        modes,diag=overlay.overlays(a,peers)
        adaptations[k]=diag
        windows={m:window_with(w,v) for m,v in modes.items()}
        ranking=replay(params,row)
        batches=defaultdict(list)
        for r in by_clip[k]:
            batches[r['wordId'],r['condition']].append(r)
        for batch in batches.values():
            proto=batch[0]
            text=proto['word'].replace('|','')
            phones=routes(text)[0]['groups']
            a,b=proto['outer']
            tracks={}; gates={}
            for name in MODES:
                win=windows[name]
                tracks[name]=group_analysis(phones,win,a,b)
                chosen=tracks[name]
                route=CandidatePath(dict(kind='recognised'),chosen['joint'],chosen['forward'],
                              chosen['backward'],0.,name)
                gates[name]=edge_eligibility(route,[a,b],win,set(),0)
            original=tracks['E20']
            assert all([q['start'],q['end']]==r['Bjoint'] for q,r in zip(original['joint'],batch))
            cache=group_options(phones,w,a,b)
            for j,r in enumerate(batch):
                item=dict(r)
                for name in MODES:
                    g=tracks[name]['joint'][j]
                    item[name+'Broad']=[g['start'],g['end']]
                    valid={p['side']:p['sample'] for p in gates[name] if p['group']==j and p['accepted']}
                    item[name+'Protected']=[valid.get('onset'),valid.get('release')]
                assert item['E20Protected']==r['partial']
                for axis,side in enumerate(('internalStart','internalEnd')):
                    if not r[side]:
                        continue
                    p=local_point(w,row,unit['traces']['coherence'],ranking,original['joint'][j],
                                  j,axis,original,r['reference'][axis],cache[j])
                    if p:
                        evidence[r['condition']].append(p)
                results.append(item)
    assert len(results)==len(old['rows'])
    names=['A','Bjoint','partial']+[m+s for m in MODES for s in ('Broad','Protected')]
    cases={}
    rankings={}
    for cond in old['byCondition']:
        chosen=[u for u in results if u['condition']==cond]
        cases[cond]={m:metrics(chosen,m) for m in names}
        count=cases[cond]['E20Protected']['edges']['n']
        rankings[cond]=stability(evidence[cond],cases[cond]['E20Broad']['edges']['reference'],count)
    corpus={}
    pairs={m:[] for m in ['E16','isolated','trajectory','context','guarded']}
    spectra={n:dist_map(getattr(overlay,n),external,n) for n in ('isolated','trajectory','context')}
    for i,r in enumerate(external):
        combos={name:score[i] for name,score in spectra.items()}
        combos['E16']=r['legacy']
        combos['guarded']=guarded(r['legacy'],combos['isolated'],combos['context'])
        for n,d in combos.items():
            pairs[n].append((r['family'],top(d)[0]))
    corpus={n:report(data) for n,data in pairs.items()}
    save(out/'internal.json',dict(byCondition=cases,rows=results,rankings=rankings,rankingRows=evidence,
                adaptations=adaptations,transfer=dict(results=corpus,
                    qualification='Initial ten seconds per NUS hold take. Provided phone family span and length floor.')))
    return len(results)


def main(out):
    start=time.perf_counter()
    overlay=Overlay()
    t=time.perf_counter()
    n=nus_probe(out,overlay)
    nus=time.perf_counter()-t
    prep,decoding=song_probe(out,overlay)
    save(out/'decoder-cost.json',dict(seconds=time.perf_counter()-start,nusSeconds=nus,
        songPrepSeconds=prep,decoderSeconds=decoding,acousticOverlays=overlay.cost,
        peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))
    print('Compared',n,'NUS rows and eight unchanged karaoke clocks',flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
