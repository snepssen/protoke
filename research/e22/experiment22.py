"""Reproduce the song regressions and evaluate protected fusion against frozen NUS rows."""
from collections import Counter, defaultdict
import json
from pathlib import Path
import resource
import sys
import tempfile
import time
import numpy as np
from decoder21 import Overlay, window_with, Models, Model, inputs, measure, direct, make_row, adaptive_edges, acoustic
from identity21 import dist_map, guarded, top
from audit20 import window_for, bounds_for
from decoder20 import CandidatePath, edge_eligibility
from fusion22 import (MODES, SIDES, accepted, inventory, local_offers, resolve, published_view,
                      release_features)
from groups19 import Evidence, Window, analyse
from internal20 import metrics
from lattice18 import routes
from song20 import group_data
import song20
from sound_inputs import R, read, save

E20=R/'runs/e20'
E21=R/'runs/e21'


def temporal_scores(overlay,data):
    short=dist_map(overlay.isolated,data,'isolated')
    context=dist_map(overlay.context,data,'context')
    return {u['id']:guarded(u['prior'],a,b) for u,a,b in zip(data,short,context)}


def reason_flags(old,new,old_group,new_group,other_intro,old_owners,new_owners,group):
    flags=[]
    oldg=old['phoneticPath']['groups'][group]
    newg=new['phoneticPath']['groups'][group]
    if oldg['occurrenceIds']!=newg['occurrenceIds']:
        flags.append('associated-observation-changed')
    a=oldg['confidence']['family']
    b=newg['confidence']['family']
    if (top(a)[0] if a else None)!=(top(b)[0] if b else None):
        flags.append('strongest-acoustic-family-changed')
    for s in SIDES:
        previous=old_group.get(s)
        current=new_group.get(s)
        if (previous or {}).get('sample')!=(current or {}).get('sample'):
            flags.append(s+'-candidate-changed')
        if previous and previous['accepted'] and (not current or not current['accepted']):
            flags.append('publication-no-longer-satisfied')
        if current and current['withinWord']:
            if not current['directionAgreement']:
                flags.append(s+'-directional-disagreement')
            if current['boundarySupport']<.39:
                flags.append(s+'-endpoint-support-below-floor')
            if current['familySupport']<.35:
                flags.append(s+'-family-support-below-floor')
            if not current['uncontested']:
                flags.append(s+'-contested')
    if other_intro:
        flags.append('other-group-introduced')
    if any(old_owners[n]!=new_owners[n] for n in set(oldg['occurrenceIds'])|set(newg['occurrenceIds'])):
        flags.append('word-ownership-changed')
    if oldg['associatedSupport']!=newg['associatedSupport']:
        flags.append('observed-interval-changed')
    a,b=oldg['associatedSupport'],newg['associatedSupport']
    if a and b and min(a[1],b[1])<=max(a[0],b[0]):
        flags.append('disjoint-old-and-new-interval')
    if not flags:
        flags.append('other-publication-change')
    return sorted(set(flags))


def audit_song(old,new):
    categories=defaultdict(Counter)
    changes=[]
    alternative=[]
    def owners(clip):
        result=defaultdict(set)
        for word in clip['words']:
            for g in word['phoneticPath']['groups']:
                for n in g['occurrenceIds']:
                    result[n].add(word['id'])
        return result
    for clip,v in old.items():
        w=new[clip]
        before,after=owners(v),owners(w)
        for a,b in zip(v['words'],w['words']):
            if inventory(a)!=inventory(b):
                alternative.append(dict(clip=clip,word=a['id'],text=a['text'],
                                        old=list(inventory(a)),new=list(inventory(b))))
                continue
            ag=a['phoneticPath']['groups']
            bg=b['phoneticPath']['groups']
            introduced={j for j,(g,h) in enumerate(zip(ag,bg)) if not g['occurrenceIds'] and h['occurrenceIds']}
            for i,(g,h) in enumerate(zip(ag,bg)):
                had=any(s is not None for s in g['independentlyLocalised'].values())
                gets=any(s is not None for s in h['independentlyLocalised'].values())
                status='lost' if had and not gets else ('newly-supported' if gets and i in introduced else None)
                if status is None:
                    continue
                edge_list=lambda word:{e['side']:e for e in word['landmarks'] if e['group']==i}
                ae,be=edge_list(a),edge_list(b)
                flags=reason_flags(a,b,ae,be,introduced-{i},before,after,i)
                categories[status].update(flags)
                changes.append(dict(clip=clip,word=a['id'],text=a['text'],group=i,family=g['expectedFamily'],
                                    status=status,reasons=flags,old=g,new=h,previousEdges=ae,currentEdges=be,
                                    correctness=None))
    assert Counter(c['status'] for c in changes)=={'lost':92,'newly-supported':46}
    return dict(changes=changes,reasonCounts=categories,alternativeRoutes=alternative)


def capture_song_variants(out,overlay):
    base=read(E20/'adaptive.json')['clips']
    material={}
    t=time.perf_counter()
    for k,data in base.items():
        audio,w=window_for(k)
        assert audio['masterOffset']==data['excerptOriginSample']
        row=dict(x=w.evidence.x,t=w.evidence.t,p=w.evidence.p,sr=w.rate)
        cand=overlay.candidates(w.items,row,w.evidence.curves,k,audio['masterOffset'],'lead')
        # Combined is replayed solely to reproduce the archived E21 regression.
        modes,_=overlay.overlays(cand)
        material[k]=(audio,w,window_with(w,modes['temporal']),window_with(w,modes['combined']))
    analysis=time.perf_counter()-t
    saved=song20.window_for
    outputs=[]
    try:
        for index in (1,2,3):
            song20.window_for=lambda k:(material[k][0],material[k][index])
            with tempfile.TemporaryDirectory(prefix='e21-paths-',dir=out) as folder:
                song20.main(Path(folder))
                outputs.append(read(Path(folder)/'adaptive.json'))
    finally:
        song20.window_for=saved
    assert outputs[0]==read(E20/'adaptive.json')
    outputs=outputs[1:]
    archived=read(E21/'decoder-songs.json')['ablation']
    for label,result in zip(('temporal','combined'),outputs):
        assert all(v==archived[label]['total'][key] for key,v in result['totals'].items())
    return base,*(q['clips'] for q in outputs),material,analysis


def coverage(words,prev):
    c=Counter()
    for w in words:
        s=w['resolution']
        c['words']+=1
        c['landmarks']+=len(w['landmarks'])
        cuts=sum(p['startKind']=='observed-internal' for p in w['presentation'])
        c['presentationCuts']+=cuts
        c['wordsWithLandmarks']+=bool(w['landmarks'])
        c['wordsWithCuts']+=cuts>0
        c['completeSoundGroups']+=s=='complete-sound-group'
        c['partialSoundGroups']+=s=='partial-sound-group'
        c['partialSyllables']+=any(q['anyEvidence'] for q in w['syllableHypotheses'])
        c['completeSyllables']+=0
        c['wholeWordFallbacks']+=s=='whole-word'
        c['missingExpectedGroups']+=sum(not g['occurrenceIds'] and not any(g['independentlyLocalised'].values())
                                        for g in w['groups'])
    c['changeInLandmarkWords']=c['wordsWithLandmarks']-prev['coverage']['wordsWithLandmarks']
    return c


def song_run(out,overlay):
    base,temporal,combined,material,analysis=capture_song_variants(out,overlay)
    audit=audit_song(base,combined)
    audit['clocked']={name:data['07']['words'][14] for name,data in
                     [('E20',base),('E21Combined',combined)]}
    payload={m:{} for m in MODES}
    costs=Counter()
    diagnostics={}
    registry={}
    by_song_cost={}
    independent=read(R/'runs/e19/hierarchy.json')['clips']
    for k,old in base.items():
        now=temporal[k]
        other=combined[k]
        assert all(old[f]==now[f]==other[f] for f in ('recording','lane','masterRate',
                    'excerptOriginSample','sampleFrameCount','evidence','eventsReference'))
        words=old['words']
        origin=old['excerptOriginSample']
        w=material[k][2]
        bounds=np.array([[p['publishedWord'][s]-origin for s in ('startSample','endSample')] for p in words])
        t=time.perf_counter()
        completion=[local_offers(p,w,origin,lim) for p,(_,_,lim) in
                    zip(words,bounds_for(bounds,w.rate,w.frames))]
        prepared=time.perf_counter()-t
        costs['localCompletionSeconds']+=prepared
        by_song_cost[k]=dict(words=len(words),sourceSeconds=w.frames/w.rate,
                             localCompletionSeconds=prepared)
        diagnostics[k]={}
        for mode in MODES:
            t=time.perf_counter()
            active,changes,drops=resolve(words,now['words'],w,origin,mode,completion)
            elapsed=time.perf_counter()-t
            costs[mode+'Seconds']+=elapsed
            by_song_cost[k][mode+'Seconds']=elapsed
            records=[published_view(p,x,w,origin) for p,x in zip(words,active)]
            assert all(p['publishedWord']==q['publishedWord'] for p,q in zip(words,records))
            archive=dict(coverage=coverage(records,old),changes=changes,
                         rejectionCounts=Counter(p['reason'] for p in drops),rejections=drops)
            payload[mode][k]=archive
            if mode=='conflict':
                diagnostics[k]=dict(words=records,recording=old['recording'],lane=old['lane'],
                    evidence=old['evidence'],eventsReference=old['eventsReference'],masterRate=w.rate,
                    sampleFrameCount=w.frames,excerptOriginSample=origin)
                all_events={e['id'] for e in independent[k]['events']}
                used={oid for row in records for g in row['groups'] for oid in g['occurrenceIds']}
                used.update(oid for row in records for e in row['landmarks'] for oid in e['occurrenceIds'])
                assert used<=all_events
                diagnostics[k]['unassignedEventIds']=sorted(all_events-used)
                diagnostics[k]['baselineUnassignedEventIds']=old['unassignedEventIds']
                registry[k]=landmark_registry(k,old,other,records,window=w,rejections=drops)
    audit['clocked']['E22']=diagnostics['07']['words'][14]
    save(out/'regression-audit.json',audit)
    save(out/'song-diagnostics.json',payload)
    save(out/'fusion.json',dict(schema='protoke.research.protected-timing/1',
        clock='integer master samples',neighbourhoodWords=3,clips=diagnostics,
        evidence='Immutable acoustic candidates are linked by the digest of the E19 hierarchy.'))
    save(out/'registry.json',dict(schema='protoke.research.landmark-registry/1',
                                 clips=registry))
    return dict(cachedScorePreparationSeconds=analysis,bySong=by_song_cost,**costs)


def landmark_registry(k,old,trial,records,window,rejections):
    registry={}
    blocked=defaultdict(list)
    for rejection in rejections:
        e=rejection['edge']
        blocked[rejection['word'],e['group'],e['side']].append(rejection)
    for before,variant,final in zip(old['words'],trial['words'],records):
        i=before['id']
        for label,word,edges in [('E20',before,accepted(before).values()),
                                 ('E21Combined',variant,accepted(variant).values()),
                                 ('E22',before,final['landmarks'])]:
            for e in edges:
                num,side,sample=e['group'],e['side'],e['sample']
                phones=inventory(word)[num][1]
                tokens=','.join(str(q) for q in e['occurrenceIds'])
                key=f"{k}/{old['lane']}/{i}/{num}/{'·'.join(phones)}/{side}/{sample}/{tokens}"
                group=word['phoneticPath']['groups'][num]
                member=registry.setdefault(key,dict(id=key,masterSample=sample,role=side,
                    word=i,wordText=word['text'],candidateGroup=num,expectedPhones=phones,
                    family=group['expectedFamily'],phoneticIdentity=group['phoneticIdentity'],
                    source=old['recording'],lane=old['lane'],sourceRef=old['eventsReference'],
                    syllables=[v['index'] for v in word['syllableHypotheses'] if num in v['groupIds']],
                    observations=e['occurrenceIds'],evidenceByStage={},
                    confidence=group['confidence'],priorAlternatives=word['alternativePaths'],
                    unresolvedConflicts=blocked[(i,num,side)],manualLock=bool(e.get('manualLock') or
                                                 word['publishedWord']['manualLock'])))
                member['evidenceByStage'][label]=e
                # Check that each recorded landmark still refers to original acoustic support.
                for n in e['occurrenceIds']:
                    obs=window.by_id[n]
                    a,b=obs['start']+old['excerptOriginSample'],obs['end']+old['excerptOriginSample']
                    assert a<=sample<=b or len(e['occurrenceIds'])>1
                if label=='E22':
                    member['protection']='manual' if member['manualLock'] else (
                        'protected-automatic' if 'E20' in member['evidenceByStage'] else 'newly-accepted')
    for v in registry.values():
        stages=v['evidenceByStage']
        if 'E22' not in stages:
            v['protection']='superseded-automatic' if 'E20' in stages else 'alternative'
    return registry


def conditional_word(routespec,track,win,a,b):
    route=CandidatePath(routespec,track['joint'],track['forward'],track['backward'],0.,'paired')
    edges=edge_eligibility(route,[a,b],win,set(),0)
    return dict(publishedWord=dict(startSample=a,endSample=b,manualLock=False),
                phoneticPath=dict(source='recognised',groups=group_data(route,edges,0,win)),landmarks=edges)


def timing_run(out,overlay):
    prior=read(E21/'internal.json')
    by_clip=defaultdict(list)
    for r in prior['rows']:
        by_clip[r['clip']].append(r)
    net=Models()
    cont=Model()
    dropped=Counter()
    detail=[]
    result=[]
    for c in inputs('hold'):
        if c.name not in by_clip:
            continue
        t,x,_=measure(c.x,c.sr)
        p=direct(x)
        z=cont(x,p)
        row=make_row(dict(x=x,t=t,p=p,z=z,a=adaptive_edges(x,p,z),sr=c.sr,frames=len(c.x)))
        obs,traces=acoustic(row,net)
        w=Window(obs['candidates'],c.sr,len(c.x),Evidence(t,x,p,traces['coherence'],traces['curves'],
                    traces['scores'],traces['restart']))
        data=overlay.candidates(w.items,row,traces['curves'],c.name,0,'lead')
        upgraded=window_with(w,temporal_scores(overlay,data))
        clip_file=by_clip[c.name][0]['fixture']
        batches=defaultdict(list)
        for r in by_clip[c.name]:
            batches[r['wordId'],r['condition']].append(r)
        for batch in batches.values():
            proto=batch[0]
            text=proto['word'].replace('|','')
            pronunciation=routes(text)[0]
            groups=pronunciation['groups']
            a,b=proto['outer']
            base_path=analyse(groups,w,a,b)
            trial_path=analyse(groups,upgraded,a,b)
            base=conditional_word(pronunciation,base_path,w,a,b)
            trial=conditional_word(pronunciation,trial_path,upgraded,a,b)
            local=local_offers(base,upgraded,0,None)
            predicted={}
            for mode in MODES:
                active,new,blocked=resolve([base],[trial],upgraded,0,mode,[local])
                predicted[mode]=active[0]
                dropped.update((proto['condition'],mode,q['reason']) for q in blocked)
                detail.append(dict(clip=c.name,fixture=clip_file,word=proto['word'],wordId=proto['wordId'],
                    condition=proto['condition'],mode=mode,changes=new,rejections=blocked))
            for j,r in enumerate(batch):
                slots=[(j,s) for s in SIDES]
                def edges(record):
                    return [record.get(slot,{}).get('sample') for slot in slots]
                assert edges(accepted(base))==r['E20Protected']
                assert edges(accepted(trial))==r['temporalProtected']
                assert [base_path['joint'][j][k] for k in ('start','end')]==r['E20Broad']
                assert [trial_path['joint'][j][k] for k in ('start','end')]==r['temporalBroad']
                e=dict(r,**{m:edges(predicted[m]) for m in MODES})
                if proto['condition']=='predicted' and r['internalEnd'] and (
                    r['E20Broad'][1]!=r['temporalBroad'][1] or e['conflict'][1]!=r['E20Protected'][1]):
                    e['releaseComparison']={mode:release_features(w.evidence,e[mode][1],w.rate)
                        for mode in ('E20Broad','temporalBroad','E20Protected','conflict') if e[mode][1] is not None}
                e['oracle']=[]
                for axis in (0,1):
                    gold=r['reference'][axis]
                    candidates=[e[n][axis] for n in ('E20Protected','temporalProtected','conflict',
                                'temporalBroad','E20Broad') if e[n][axis] is not None]
                    valid=[x for x in candidates if abs(x-gold)<=.030*r['rate']]
                    e['oracle'].append(min(valid,key=lambda s:abs(s-gold)) if valid else None)
                result.append(e)
    assert len(result)==380
    modes=('A','E20Broad','E20Protected','combinedBroad','combinedProtected','temporalBroad',
           'temporalProtected',*MODES,'oracle')
    metrics_by={cond:{m:metrics([r for r in result if r['condition']==cond],m) for m in modes}
                for cond in prior['byCondition']}
    for cond,methods in metrics_by.items():
        for m in ('A','E20Broad','E20Protected','combinedBroad','combinedProtected','temporalBroad',
                  'temporalProtected'):
            serial=json.loads(json.dumps(methods[m],default=lambda v:v.item()))
            assert serial==prior['byCondition'][cond][m]
    save(out/'timing.json',dict(byCondition=metrics_by,rows=result,decisions=detail,
            rejections=[dict(condition=c,mode=m,reason=r,count=n) for (c,m,r),n in dropped.items()],
            scope='NUS observed comparison conditional on known lyric identity. Oracle is a role-wise reference ceiling.'))
    return len(result)


def main(out):
    start=time.perf_counter()
    overlay=Overlay()
    t=time.perf_counter()
    n=timing_run(out,overlay)
    timing_seconds=time.perf_counter()-t
    runtime=song_run(out,overlay)
    save(out/'experiment-cost.json',dict(NUSSeconds=timing_seconds,**runtime,
               peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
               totalSeconds=time.perf_counter()-start))
    print('Compared',n,'NUS rows and classified 92 lost and 46 newly supported E21 song groups.',flush=True)


if __name__=='__main__':
    main(Path(sys.argv[1]))
