"""Role-level fusion on observed samples with conservative local completion."""
from collections import Counter
import numpy as np
from decoder20 import EDGE_FLOOR, PROXIMITY_MS, classify
from groups19 import directional, group_options
from song20 import presentation, syllable_candidates

SIDES=('onset','release')
MODES=('additive','conflict','onsetOnly','releaseOnly')


def inventory(word):
    return tuple((g['expectedFamily'],tuple(g['expectedPhones'])) for g in word['phoneticPath']['groups'])


def accepted(word):
    return {(e['group'],e['side']):dict(e) for e in word['landmarks'] if e['accepted']}


def release_features(ev,sample,rate):
    i=ev.ix(sample)
    hop=ev.t[1]-ev.t[0]
    width=max(1,round(.020*rate/hop))
    pre=slice(max(0,i-width),i+1)
    post=slice(i,min(len(ev.t),i+width+1))
    v=ev.snapshot(sample,rate)
    fric=float(ev.p[pre,4].mean()-ev.p[post,4].mean())
    continuity=float(ev.coherence[pre,1].mean()-ev.coherence[post,1].mean())
    taper=max(0.,-v['levelChangeDb'])
    voicing_loss=max(0.,-v['voicingChange'])
    return dict(levelTaperDb=taper,voicingLoss=voicing_loss,fricationLoss=fric,
                continuityLoss=continuity,shapeMotionDb=v['shapeChangeDb'],
                directRelease=v['release'],directAttack=v['onset'],dipDb=v['dipDb'],
                highBandDb=v['highBandDeltaDb'],continuity50=v['coherence50'],
                harmonicShape=v['pitchRelativeEnvelopeChange'],pitchStep=v['pitchStepSemitones'])


def physical_support(d,family,side):
    if side=='onset':
        return d['directAttack']>=.40 and (d['dipDb']>=6 or d['shapeMotionDb']>=6)
    if d['directRelease']<.38:
        return False
    if family=='noise':
        return d['fricationLoss']>=.12 or (d['highBandDb']<=-6 and d['levelTaperDb']>=3)
    if family in ('vowel','nasal'):
        if d['continuity50']>=.78 and d['voicingLoss']<.16 and d['shapeMotionDb']<7:
            return False
        return (d['voicingLoss']>=.16 or d['continuityLoss']>=.16 or
               (d['shapeMotionDb']>=6 and (d['levelTaperDb']>=4 or d['directAttack']>=.45)))
    return (d['shapeMotionDb']>=6 or d['dipDb']>=8) and (
            d['directAttack']>=.35 or d['levelTaperDb']>=4)


def observation(edge, family, window, origin):
    ids=edge['occurrenceIds']
    obs=[window.by_id[i] for i in ids]
    return dict(start=min(o['start'] for o in obs)+origin,
                end=max(o['end'] for o in obs)+origin,
                occurrenceIds=ids,family=family)


def local_offers(word,window,origin,limits):
    groups=inventory(word)
    if not groups:
        return []
    keep=accepted(word)
    p=word['publishedWord']
    a,b=p['startSample']-origin,p['endSample']-origin
    rate=window.rate
    cache=group_options(groups,window,a,b,limits,PROXIMITY_MS)
    locked_groups={i for i,_ in keep}
    for i,candidates in enumerate(cache):
        fixed=[v for (k,_),v in keep.items() if k==i]
        left=max([a]+[v['sample']-origin for (k,_),v in keep.items() if k<i])
        right=min([b]+[v['sample']-origin for (k,_),v in keep.items() if k>i])
        if fixed:
            def compatible(q):
                return all(q['start' if e['side']=='onset' else 'end']==e['sample']-origin and
                           bool(set(q['occurrenceIds'])&set(e['occurrenceIds'])) for e in fixed)
            cache[i]=[q for q in candidates if compatible(q)]
        else:
            cache[i]=[q for q in candidates if q['start']>=left-.020*rate and
                      q['end']<=right+.020*rate]
    f=directional(groups,cache,rate)
    h=directional(groups,cache,rate,reverse=True)
    found=[]
    for i,g in enumerate(f):
        for j,side in enumerate(SIDES):
            if (i,side) in keep or not 0<i+j<len(groups):
                continue
            axis='start' if j==0 else 'end'
            s=g[axis]
            if s is None or h[i][axis] is None or abs(h[i][axis]-s)>.010*rate:
                continue
            if (word['phoneticPath']['source'] not in ('recognised','supplied') or
                not a+.012*rate<=s<=b-.012*rate or g[axis+'Confidence']<EDGE_FLOOR):
                continue
            family=max(window.by_id[n]['sound']['probability'].get(groups[i][0],0) for n in g['occurrenceIds'])
            if family<.35:
                continue
            found.append(dict(group=i,side=side,sample=s+origin,occurrenceIds=g['occurrenceIds'],
                transition=i+j,withinWord=True,directionAgreement=True,timedEvidence=True,
                boundarySupport=g[axis+'Confidence'],uncontested=True,familySupport=family,accepted=True,
                proposal='local-anchored',anchoredGroup=i in locked_groups))
    return found


def clock_conflict(candidate, installed, rate):
    """Check role ordering with the same small coarticulation allowance as E19."""
    for edge in installed:
        if edge['group']==candidate['group']:
            if edge['side']==candidate['side']:
                continue
            a,b=(edge,candidate) if edge['side']=='onset' else (candidate,edge)
            if a['sample']>=b['sample']:
                return 'inverted-articulation'
        else:
            left,right=(edge,candidate) if edge['group']<candidate['group'] else (candidate,edge)
            slack=.020*rate if left['side']=='release' and right['side']=='onset' else 0
            if left['sample']>right['sample']+slack:
                return 'conflicting-order'
    return None


def replacement(old,new,old_phys,new_phys,family,rate):
    if old.get('manualLock'):
        return 'manual-lock'
    if abs(old['sample']-new['sample'])<.012*rate:
        return 'same-or-nearby-baseline'
    strength=new['boundarySupport']-old['boundarySupport']
    if (new['proposal']=='E21-qualified' and strength>=.14 and
        physical_support(new_phys,family,new['side']) and
        not physical_support(old_phys,family,old['side'])):
        return None
    return 'baseline-contradiction-unproven'


def same_articulation(new,old,side,rate):
    shared=bool(set(new['occurrenceIds'])&set(old['occurrenceIds']))
    common=max(0,min(new['end'],old['end'])-max(new['start'],old['start']))
    # Distinct candidate variants can refine one end while agreeing at the other end.
    other='start' if side=='release' else 'end'
    return shared or (abs(new[other]-old[other])<=.020*rate and
                      common>=.65*min(new['end']-new['start'],old['end']-old['start']))


def claims_conflict(i,candidate,words,active,window,origin):
    group=candidate['group']
    family=inventory(words[i])[group][0]
    new=observation(candidate,family,window,origin)
    nearby=list(range(max(i-2,0),min(i+3,len(words))))
    for j in nearby:
        for (k,_),other in active[j].items():
            old=observation(other,inventory(words[j])[k][0],window,origin)
            if i==j and k==group:
                if not same_articulation(new,old,candidate['side'],window.rate):
                    return 'incompatible-observed-interval'
                continue
            if i==j and set(old['occurrenceIds'])&set(new['occurrenceIds']):
                return 'shared-observation-within-word'
            def local(q):
                return dict(q,start=q['start']-origin,end=q['end']-origin)
            l,r=(i,j) if i<=j else (j,i)
            a,b=(new,old) if i<=j else (old,new)
            relation=classify(local(a),local(b),window,words[l]['publishedWord']['endSample']-origin,
                              words[r]['publishedWord']['startSample']-origin)
            if relation=='competing-claim':
                return 'competing-word-ownership' if i!=j else 'incompatible-observed-interval'
            if relation=='shared-coarticulation-hypothesis':
                return 'unresolved-shared-articulation'
    return None


def resolve(words,alternatives,window,origin,mode,local=None):
    active=[accepted(w) for w in words]
    drops=[]
    changes=[]
    options=[]
    if local is None:
        local=[[] for _ in words]
    for i,(word,next_word) in enumerate(zip(words,alternatives)):
        starts=list(active[i].values())
        for edge in starts:
            edge['proposal']='E20-protected'
            edge['manualLock']=bool(word['publishedWord']['manualLock'] or edge.get('manualLock'))
        trial=accepted(next_word)
        if inventory(word)!=inventory(next_word):
            drops.extend(dict(word=i,reason='alternative-pronunciation',edge=e) for e in trial.values())
            trial={}
        candidates=[dict(e,proposal='E21-qualified') for e in trial.values()]
        if mode!='additive':
            candidates+=local[i]
        for x in candidates:
            if mode=='onsetOnly' and x['side']!='onset' or mode=='releaseOnly' and x['side']!='release':
                continue
            options.append((i,x))
    options.sort(key=lambda t:(t[1]['proposal']!='E21-qualified',-t[1]['boundarySupport'],t[0],
                               t[1]['group'],t[1]['side'],t[1]['sample']))
    seen=set()
    for i,e in options:
        slot=(e['group'],e['side'])
        key=(i,slot,e['sample'],tuple(e['occurrenceIds']))
        if key in seen:
            continue
        seen.add(key)
        old=active[i].get(slot)
        if old is not None and old['sample']==e['sample']:
            continue
        word=words[i]
        if word['publishedWord']['manualLock'] or (old and old.get('manualLock')):
            reason='manual-lock'
        elif old and (mode=='additive' or old['proposal']!='E20-protected'):
            reason='already-resolved'
        else:
            reason=None
        family=inventory(word)[e['group']][0]
        if not reason and old:
            reason=replacement(old,e,release_features(window.evidence,old['sample']-origin,window.rate),
                               release_features(window.evidence,e['sample']-origin,window.rate),family,window.rate)
        if not reason and e['proposal']=='local-anchored':
            d=release_features(window.evidence,e['sample']-origin,window.rate)
            if not physical_support(d,family,e['side']):
                reason='weak-independent-physical-support'
        if not reason:
            reason=clock_conflict(e,[x for k,x in active[i].items() if k!=slot],window.rate)
        if not reason:
            if old:
                del active[i][slot]
            reason=claims_conflict(i,e,words,active,window,origin)
            if old:
                active[i][slot]=old
        if reason:
            drops.append(dict(word=i,reason=reason,edge=e))
        else:
            active[i][slot]=e
            obs=release_features(window.evidence,e['sample']-origin,window.rate)
            changes.append(dict(word=i,edge=e,previous=old,physical=obs))
    return active,changes,drops


def published_view(word,active,window,origin):
    groups=[]
    for i,g in enumerate(word['phoneticPath']['groups']):
        claims={s:active[(i,s)] for s in SIDES if (i,s) in active}
        links={s:observation(e,g['expectedFamily'],window,origin) for s,e in claims.items()}
        groups.append(dict(g,independentlyLocalised={s:claims[s]['sample'] if s in claims else None for s in SIDES},
            endpointEvidence=links))
    p=word['publishedWord']
    landmarks=list(active.values())
    preferred={(v['expectedGroups'][0],v['startSample']) for v in word['presentation']
               if v['startKind']=='observed-internal'}
    chosen={e['transition']:e for e in landmarks if (e['transition'],e['sample']) in preferred}
    minimum=.012*window.rate
    for edge in sorted(landmarks,key=lambda e:(-e['boundarySupport'],e['side']!='onset')):
        n,s=edge['transition'],edge['sample']
        left=max([p['startSample']]+[v['sample'] for i,v in chosen.items() if i<n])
        right=min([p['endSample']]+[v['sample'] for i,v in chosen.items() if i>n])
        if n not in chosen and s-left>=minimum and right-s>=minimum:
            chosen[n]=edge
    parts=presentation(p['startSample'],p['endSample'],groups,list(chosen.values()),window.rate)
    syllables=syllable_candidates(groups,parts)
    if (word['resolution']=='complete-sound-group' and
        len(landmarks)>=len(accepted(word)) and all(e['proposal']=='E20-protected' for e in landmarks)):
        resolution='complete-sound-group'
    else:
        resolution='partial-sound-group' if len(parts)>1 else 'whole-word'
    return dict(id=word['id'],text=word['text'],publishedWord=p,groups=groups,
                landmarks=landmarks,presentation=parts,syllableHypotheses=syllables,resolution=resolution)
