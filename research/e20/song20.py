"""Decode the eight karaoke excerpts without editing a published word sample."""
from collections import Counter
import resource
import sys
import time
from pathlib import Path
import numpy as np
from audit20 import E18,E19,bounds_for,window_for
from decoder20 import (ROUNDS, edge_eligibility, relation_index, solve, word_catalog)
from hierarchy19 import eligible, ordered
from sound_inputs import read,save,digest


def group_data(path,edges,offset,window):
    output=[]
    for i,g in enumerate(path.groups):
        onset=next((x for x in edges if x['group']==i and x['side']=='onset'),None)
        release=next((x for x in edges if x['group']==i and x['side']=='release'),None)
        ids=g['occurrenceIds']
        associated=[window.by_id[x] for x in ids]
        q=g['start'],g['end']
        intensity=None
        tracked=None
        if ids and None not in q:
            a,b=(window.evidence.ix(t) for t in q)
            intensity=float(window.evidence.x[a:b+1,0].mean())
            voicing=float(window.evidence.x[a:b+1,-4].mean())
            tracked=float(window.evidence.coherence[a:b+1,3].mean())
        else:
            voicing=None
        family = {k:max(u['sound']['probability'].get(k,0) for u in associated)
                  for k in ('breath','closure','nasal','noise','vowel')} if associated else {}
        output.append(dict(index=i,expectedFamily=g['family'],expectedPhones=g['phones'],
          phoneticIdentity=None,phoneticStatus='expected pronunciation only',occurrenceIds=ids,
          unresolvedEvidence=g['unresolvedEvidence'],associatedSupport=None if None in q else
                  [q[0]+offset,q[1]+offset],
          independentlyLocalised=dict(onset=onset['sample'] if onset and onset['accepted'] else None,
                                      release=release['sample'] if release and release['accepted'] else None),
          confidence=dict(existence=max((u['score'] for u in associated),default=None),
                   onsetLocalisation=g['startConfidence'],releaseLocalisation=g['endConfidence'],
                   continuity=tracked,voicing=voicing,family=family,intensityDb=intensity,
                   phoneticIdentity=None,wordAssociation=dict(pathUtility=g.get('utility'),
                        directionsAgreeOnAnyEdge=any(x['directionAgreement'] for x in (onset,release) if x),
                        contested=any(not x['uncontested'] for x in (onset,release) if x)),
                   syllableAssociation=None,displayAssociation=None,
                   laneAssociation='registered lead input, source attribution unresolved'),
          orthographicGroups=None,glyphClusters=None))
    return output


def presentation(a,b,groups,edges,rate):
    """Use only a published outer edge or an existing accepted internal sample."""
    by_transition={}
    for e in edges:
        if e['accepted']:
            by_transition.setdefault(e['transition'],[]).append(e)
    # Choose one observed edge per transition. Separate onset and release remain above.
    proposed=[max(v,key=lambda e:(e['boundarySupport'],e['side']=='onset'))
              for j,v in sorted(by_transition.items())]
    cuts=[(0,a,'published-word')]
    for e in proposed:
        if e['sample']-cuts[-1][1]>=.012*rate and b-e['sample']>=.012*rate:
            cuts.append((e['transition'],e['sample'],'observed-internal'))
    cuts.append((len(groups),b,'published-word'))
    fallback=[]
    if not groups:
        return fallback
    for (i,s,label),(j,t,next_label) in zip(cuts,cuts[1:]):
        if t>=s:
            fallback.append(dict(startSample=s,endSample=t,expectedGroups=list(range(i,j)),
                startKind=label,endKind=next_label,
                status='combined-unresolved' if j-i>1 else 'single-group presentation region',
                interpolation=None,glyphClusters=None))
    return fallback


def syllable_candidates(groups,pieces):
    vowels=[i for i,g in enumerate(groups) if g['expectedFamily']=='vowel']
    if len(vowels)<2:
        return []
    starts=[0]+[max(l+1,r-1) for l,r in zip(vowels,vowels[1:])]
    ends=starts[1:]+[len(groups)]
    output=[]
    safe={p['expectedGroups'][0]:p['startSample'] for p in pieces if p['expectedGroups']
          and p['startKind']=='observed-internal'}
    for i,(l,r,nucleus) in enumerate(zip(starts,ends,vowels)):
        left=safe.get(l)
        right=safe.get(r)
        voc=groups[nucleus]['independentlyLocalised']
        output.append(dict(index=i,groupIds=list(range(l,r)),nucleus=nucleus,
                           localisedInternalOnset=left,localisedInternalRelease=right,
                           anyEvidence=bool(left is not None or right is not None) and
                                       any(x is not None for x in voc.values()),
                           status='partial pronunciation hypothesis',source='observed internal transition'))
    return output


def main(out):
    start_time=time.perf_counter()
    prev_file=E19/'hierarchy.json'
    prev=read(prev_file)['clips']
    score_out,clips,claims={}, {},{}
    for k,row in prev.items():
        t0=time.perf_counter()
        audio,w=window_for(k)
        rate,offset=audio['rate'],audio['masterOffset']
        words=row['words']
        alignment=read(E18/f'{k}.alignment.json')
        bounds=np.array([[v['startSample']-offset,v['endSample']-offset] for v in words])
        catalogs=[word_catalog(w,p['lattice'],a,b,limits,words[i]['pronunciationRoute'])
                  for i,(p,(a,b,limits)) in enumerate(zip(alignment['pronunciations'],
                                               bounds_for(bounds,rate,w.frames)))]
        prep_time=time.perf_counter()-t0
        solutions={}
        score_out[k]={}
        for size in ROUNDS:
            t=time.perf_counter()
            path,utility=solve(catalogs,bounds,w,size)
            rel=relation_index(path,bounds,w)
            bad={(r[side+'Word'],r[side+'Group']) for r in rel for side in ('left','right')
                 if r['status'] in {'competing-claim','shared-coarticulation-hypothesis'}}
            edges=[edge_eligibility(q,b,w,bad,i,offset) for i,(q,b) in enumerate(zip(path,bounds))]
            options=dict(relations=Counter(r['status'] for r in rel),seconds=time.perf_counter()-t,
                         totalUtility=utility,observedGroups=sum(bool(g['occurrenceIds']) for p in path
                                                              for g in p.groups),
                         supportedLandmarks=sum(u['accepted'] for seq in edges for u in seq),
                         wordsWithLandmarks=sum(any(u['accepted'] for u in seq) for seq in edges))
            score_out[k][size]=options
            solutions[size]=(path,rel,bad,edges)
        old,old_rel,_,_ = solutions[1]
        new,new_rel,bad,all_edges = solutions[3]
        used=set()
        records=[]
        coverage=Counter()
        old_bad={(r[side+'Word'],r[side+'Group']) for r in old_rel for side in ('left','right')
                 if r['status']=='competing-claim'}
        new_bad={(r[side+'Word'],r[side+'Group']) for r in new_rel for side in ('left','right')
                 if r['status']=='competing-claim'}
        prev_associations={(i,x) for i,p in enumerate(old) for g in p.groups for x in g['occurrenceIds']}
        new_associations={(i,x) for i,p in enumerate(new) for g in p.groups for x in g['occurrenceIds']}
        for i,(v,p,edges) in enumerate(zip(words,new,all_edges)):
            begin,end=v['startSample'],v['endSample']
            groups=group_data(p,edges,offset,w)
            supports=[g['associatedSupport'] for g in groups if g['associatedSupport']]
            observed=[q for q in p.groups if q['occurrenceIds']]
            full=(len(p.groups)>1 and len(observed)==len(p.groups) and ordered(p.groups) and
                  p.route['kind'] in ('recognised','supplied') and all(
                    eligible(u,f,begin-offset,end-offset) and eligible(u,h,begin-offset,end-offset)
                    and (i,j) not in bad for j,(u,f,h) in enumerate(zip(p.groups,p.forward,p.backward))))
            safe=presentation(begin,end,groups,edges,rate)
            cuts=[q for q in safe if q['startKind']=='observed-internal']
            syll=syllable_candidates(groups,safe)
            complete_syllables=bool(v['supportedSyllables'] and full and p.label=='joint' and
                                   [q['occurrenceIds'] for q in p.groups]==
                                   [q['occurrenceIds'] for q in v['soundGroups']])
            has_partial_syllable=any(q['anyEvidence'] for q in syll)
            used.update(x for q in p.groups for x in q['occurrenceIds'])
            coverage['words']+=1
            coverage['completeSoundGroups']+=full
            coverage['completeSyllables']+=complete_syllables
            coverage['wordsWithLandmarks']+=any(q['accepted'] for q in edges)
            coverage['supportedInternalLandmarks']+=sum(q['accepted'] for q in edges)
            coverage['distinctPresentationCuts']+=len(cuts)
            coverage['partialSoundGroups']+=bool(cuts) and not full
            coverage['wordsWithPartialOrCompletePresentation']+=bool(cuts) or full
            coverage['partialSyllables']+=has_partial_syllable and not complete_syllables
            resolution='complete-sound-group' if full else ('partial-sound-group' if cuts else 'whole-word')
            coverage[resolution]+=1
            authority=dict(startSample=begin,endSample=end,manualLock=v['manualLock'])
            recipe = alignment['pronunciations'][i]
            omission = alignment['optionalReading'][i].get('omitted',False)
            shadow = [dict(kind=q['kind'],text=q['text'],expected=q['groups'])
                      for q in recipe['lattice'] if q['kind']!=p.route['kind']]
            records.append(dict(id=i,text=v['text'],publishedWord=authority,
                acousticSupport=[min(q[0] for q in supports),max(q[1] for q in supports)] if supports else None,
                phoneticPath=dict(source=p.route['kind'],text=p.route['text'],selection=p.label,
                                  groups=groups, optionalReadings=shadow,
                                  optionalOmission=dict(proposed=omission,
                                      published=False, status='unresolved')),
                landmarks=edges,syllableHypotheses=syll,presentation=safe,resolution=resolution,
                previousStrictResolution=v['resolution'],wholeWordFallback=resolution=='whole-word',
                alternativePaths=[dict(route=q.route['kind'],source=q.label,
                    eventIds=[g['occurrenceIds'] for g in q.groups]) for q in catalogs[i][:4]]))
        by_id={e['id']:e for e in row['events']}
        coverage['unassignedAcousticCandidates']=len(by_id)-len(used)
        coverage['unassignedProtectedCandidates']=sum(u['selectedAcoustically'] for i,u in by_id.items()
                                                        if i not in used)
        clips[k]=dict(recording=row['recording'],masterRate=rate,excerptOriginSample=offset,
            sampleFrameCount=w.frames,lane='lead',eventsReference=dict(path='e19/hierarchy.json',
                sha256=digest(prev_file),clip=k,readWholeStream=True), evidence=row['evidence'],
            words=records,unassignedEventIds=sorted(set(by_id)-used),coverage=coverage)
        claims[k]=dict(priorOneWordRelations=old_rel,newThreeWordRelations=new_rel,
                      oldConflictGroupCount=len(old_bad),remainingConflictGroupCount=len(new_bad),
                      removedAssociations=sorted(prev_associations-new_associations),
                      addedAssociations=sorted(new_associations-prev_associations),
                      prepSeconds=prep_time,catalogPaths=sum(map(len,catalogs)),words=len(words))
        print(k,dict(coverage),flush=True)
    total=Counter()
    for c in clips.values():
        total.update(c['coverage'])
    save(out/'adaptive.json',dict(schema='protoke.research.partial-timing/2',
         clock='integer master samples',neighbourhoodWords=3,clips=clips,totals=total))
    save(out/'ownership.json',claims)
    save(out/'size-sweep.json',score_out)
    save(out/'song-cost.json',dict(seconds=time.perf_counter()-start_time,
                                  peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__=='__main__':
    main(Path(sys.argv[1]))
