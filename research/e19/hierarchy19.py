"""Produce a local rendering-neutral timing contract and test junction assignment."""
from collections import Counter
from pathlib import Path
import math
import resource
import sys
import time
import numpy as np
from evaluate18 import inputs, measure, summary, SPLITS
from continuity import context
from groups19 import Evidence, Window, analyse, strict
from junction19 import MARGINS, choose_pair, apply_pairs, word_locks, relation_report
from sound_inputs import R, read, save

E18 = R/'runs/e18'
FAMILIES = ('breath','closure','nasal','noise','vowel')


def route_for(lattice,window,a,b,limit):
    readings = []
    for route in lattice:
        groups = route['groups']
        if not groups:
            continue
        # A repeat or stutter needs evidence of a restart, in addition to class fit.
        if route['kind'] in ('repeat','stutter'):
            lo,hi = window.evidence.t.searchsorted([a,b])
            if not np.any(window.evidence.restart[lo:hi]>=.33):
                continue
        diag = analyse(groups,window,a,b,limit)
        normal = diag['score']/len(groups)-route['penalty']
        readings.append((normal,route,diag))
    if not readings:
        return dict(text=None,kind='unresolved',groups=[],penalty=0),dict(
                    joint=[],forward=[],backward=[],agreement=[],anchorIndex=None),[]
    readings.sort(key=lambda q:-q[0])
    _,chosen,trace = readings[0]
    others = [dict(kind=route['kind'],text=route['text'],score=score,
                   observedIds=[u['occurrenceIds'] for u in d['joint']])
              for score,route,d in readings[1:4]]
    return chosen,trace,others


def interval_obj(samples, offset, confidences=(None,None)):
    a,b = samples
    return dict(startSample=None if a is None else int(a+offset),
                endSample=None if b is None else int(b+offset),
                onsetConfidence=confidences[0],releaseConfidence=confidences[1])


def group_doc(q, offset, j):
    d=dict(id=j,family=q['family'],phones=q['phones'],occurrenceIds=q['occurrenceIds'],
           unresolvedEvidence=q['unresolvedEvidence'],phonemeStatus='hypothesis',
           spellingGroup=None,displayGlyphGroup=None,provenance='E19 acoustic association')
    d.update(interval_obj((q['start'],q['end']),offset,(q['startConfidence'],q['endConfidence'])))
    return d


def ordered(intervals):
    return all(x['end']<=y['start'] for x,y in zip(intervals,intervals[1:]))


def eligible(q, agreed, a, b):
    return bool(q['occurrenceIds'] and q['occurrenceIds']==agreed['occurrenceIds'] and
                a<=q['start']<q['end']<=b and min(q['startConfidence'],q['endConfidence'])>=.39)


def syllables(groups, reliable, offset, a, b, agreement):
    # Assign onset clusters to the next nucleus when unambiguous. Endpoints
    # come from existing observed groups. Missing clusters do not get fake cuts.
    nuclei = [i for i,q in enumerate(groups) if q['family']=='vowel']
    if len(nuclei)<2:
        return [],False
    starts = [0]+[max(l+1,r-1) for l,r in zip(nuclei,nuclei[1:])]
    ends = starts[1:]+[len(groups)]
    result = []
    for s,t,nucleus in zip(starts,ends,nuclei):
        subset = groups[s:t]
        known = [q for q,agree in zip(subset,agreement[s:t]) if q['occurrenceIds'] and
                 q['occurrenceIds']==agree['occurrenceIds']]
        good = bool(known and reliable[nucleus] and
                    (t-s==1 or len(known)>=2) and ordered(known) and
                    a<=known[0]['start']<known[-1]['end']<=b)
        x,y = (known[0]['start'],known[-1]['end']) if good else (None,None)
        weights = (known[0]['startConfidence'],known[-1]['endConfidence']) if good else (None,None)
        result.append(dict(groupIds=list(range(s,t)),status='hypothesis' if good else 'unresolved',
            provenance='observed nucleus and directed group agreement',
            occurrenceIds=sorted({i for q in known for i in q['occurrenceIds']}),
            **interval_obj((x,y),offset,weights)))
    valid = all(q['startSample'] is not None for q in result)
    if valid:
        valid = all(l['endSample']<=r['startSample'] for l,r in zip(result,result[1:]))
    return result,valid


def phrase_docs(words, rate):
    phrases = []
    if not words:
        return phrases
    for w in words:
        if not phrases or w['startSample']-phrases[-1]['endSample']>.42*rate:
            phrases.append(dict(id=len(phrases),startSample=w['startSample'],endSample=w['endSample'],
                onsetConfidence=None,releaseConfidence=None,wordIds=[],status='timed word cluster',
                identity=None,provenance='word timing and inter-word gap'))
        phrases[-1]['endSample'] = max(w['endSample'],phrases[-1]['endSample'])
        phrases[-1]['wordIds'].append(w['id'])
        w['phraseId'] = phrases[-1]['id']
    return phrases


def tracks(out, rows):
    counts, results, junctions = {}, {}, {}
    hot = {}
    t0 = time.perf_counter()
    for k,row in rows.items():
        alignment = row['pipeline']
        rate,offset = alignment['rate'],alignment['masterOffset']
        audio = read(E18/f'{k}.acoustic.json')
        with np.load(E18/f'{k}.evidence.npz') as data, np.load(R/f'runs/e12/{k}.npz') as raw:
            e = Evidence(data['samples'],raw['x'],raw['p'],data['coherence'],data['curves'],
                         data['scores'],data['restart'],raw['lead'],raw['back'],context(raw['x'])[:,30:40])
        w = Window(audio['candidates'],rate,audio['frames'],e)
        span = np.rint(row['before']*rate).astype(int)-offset
        locked = word_locks(alignment)
        readings = alignment['pronunciations']
        bases = [p['lattice'][0]['groups'] for p in readings]
        endpoints = [np.array(sorted({u[axis] for u in w.items} | set(audio[open_key])),dtype=int)
                     for axis,open_key in [('end','openReleases'),('start','openStarts')]]
        pairs = []
        for i in range(len(span)-1):
            left,right = span[i],span[i+1]
            prev_kind = bases[i][-1][0] if bases[i] else 'unknown'
            next_kind = bases[i+1][0][0] if bases[i+1] else 'unknown'
            pair = choose_pair(w,left,right,prev_kind,next_kind,endpoints[0],endpoints[1],
                               locked[i],locked[i+1])
            pair.update(previous=i,following=i+1,
                        releaseEvidence=e.snapshot(pair['proposal']['release'],rate),
                        attackEvidence=e.snapshot(pair['proposal']['attack'],rate))
            pairs.append(pair)
        hot[k] = (span,pairs,rate,offset)
        words, internal, used = [], [], set()
        claims = {}
        for i,(a,b) in enumerate(span):
            a,b = int(a),int(b)
            early = span[i-1,0]+.025*rate if i else 0
            late = span[i+1,1]-.025*rate if i+1<len(span) else w.frames
            same = strict(bases[i],w,a,b)[1] if b>a else []
            chosen,path,alts = route_for(readings[i]['lattice'],w,a,b,(early,late)) if b>a else (
                  dict(kind='unresolved',text=None),dict(joint=[],agreement=[],anchorIndex=None),[])
            group_path,agree = path['joint'],path['agreement']
            for q in group_path:
                for key in q['occurrenceIds']:
                    claims.setdefault(key,[]).append(i)
            record = dict(id=i,text=row['native'][i]['text'],wordAssociation=chosen['text'],
                pronunciationRoute=chosen['kind'],source='native word and E19 acoustic analysis',
                manualLock=bool(row['native'][i].get('manual') or row['native'][i].get('status') in
                    ('manuallyLocked','manuallyVerified','deliberatelyUntimed')),anchorIndex=path['anchorIndex'],
                **interval_obj((a,b),offset,(w.edge(a,bases[i][0][0] if bases[i] else 'unknown',0),
                                             w.edge(b,bases[i][-1][0] if bases[i] else 'unknown',1))),
                alternatives=alts)
            words.append(record)
            internal.append((same,group_path,agree,a,b))
        tally = Counter(wordCount=len(words), occurrenceCount=len(w.items))
        for record,(same,groups,agree,a,b) in zip(words,internal):
            shared = {key for u in groups for key in u['occurrenceIds'] if len(set(claims[key]))>1}
            good = [eligible(u,v,a,b) and not shared.intersection(u['occurrenceIds'])
                    for u,v in zip(groups,agree)]
            sound_supported = len(groups)>=2 and all(good) and ordered(groups)
            sy, syllable_supported = syllables(groups,good,offset,a,b,agree)
            if shared:
                tally['wordsSharingEvidence'] += 1
                syllable_supported = False
            if sound_supported:
                tally['supportedSoundGroups'] += 1
            if syllable_supported:
                tally['supportedSyllables'] += 1
            resolution = 'sound-group' if sound_supported else ('syllable' if syllable_supported else 'word')
            tally[resolution] += 1
            left_groups = sum(q['start'] is not None for q in same)
            right_groups = sum(q['start'] is not None for q in groups)
            tally['strictLinkedGroups'] += left_groups
            tally['flexibleLinkedGroups'] += right_groups
            tally['flexibleOutsideWord'] += sum(q['start'] is not None and
                (q['start']<a or q['end']>b) for q in groups)
            tally['agreedRenderableGroups'] += sum(good)
            used.update(i for q in groups for i in q['occurrenceIds'])
            record.update(resolution=resolution,supportedSoundGroups=sound_supported,
                supportedSyllables=syllable_supported,syllables=sy,sharedOccurrenceIds=sorted(shared),
                strictGroups=[group_doc(q,offset,j) for j,q in enumerate(same)],
                soundGroups=[group_doc(q,offset,j) for j,q in enumerate(groups)],
                inspectionWindow=interval_obj((max(0,a-.1*rate),min(w.frames,b+.1*rate)),offset))
        events = []
        for u in w.items:
            a,b = u['start'],u['end']
            i,j = e.ix(a),e.ix(b)
            pitch = e.x[i:j+1,-3]*500
            voice = e.x[i:j+1,-4]
            median = np.median(pitch[pitch>0]) if np.any(pitch>0) else None
            linked = sorted(set(claims.get(u['id'],[])))
            events.append(dict(id=u['id'], **interval_obj((a,b),offset,(float(e.curves[i,0]),float(e.curves[j,1]))),
                 associationWordIds=linked,identity=None, independent=True, selectedAcoustically=u['selected'],
                 hypotheses=u['sources'], provenance='E18 spelling-independent acoustic pool',
                 familyScores=u['sound']['probability'],
                 pitchHz=None if median is None else float(median),
                 pitchCoverage=float(np.mean(pitch>0)),voicing=float(np.mean(voice)),
                 intensityDb=float(e.x[i:j+1,0].mean()),sustained=float(e.coherence[i:j+1,3].mean()),
                 restart=float(e.restart[i:j+1].max()),evidenceRange=[i,j+1],status='associated hypothesis'
                     if linked else 'unresolved vocal event'))
        unresolved = [u['id'] for u in events if not u['associationWordIds']]
        tally['unresolvedVocalEvents'] = len(unresolved)
        tally['unresolvedProtectedEvents'] = sum(u['selectedAcoustically'] and not u['associationWordIds']
                                                  for u in events)
        regions = [dict(id=i,**interval_obj((a,b),offset),identity=None,
                        provenance='E18 state coherence',status='acoustic region')
                   for i,(a,b) in enumerate(audio['regions'])]
        results[k] = dict(recording=row['ann']['name'],masterRate=rate,excerptOriginSample=offset,
            sampleFrameCount=w.frames,lane='lead',phrases=phrase_docs(words,rate),words=words,regions=regions,
            evidence=dict(frameArrays=f'e18/{k}.evidence.npz',clock='local plus excerptOriginSample',
                          spectralSource=f'e12/{k}.npz',modulationChannels=['pitch','voiced','coherence','restart']),
            events=events,unassignedEventIds=unresolved,open=[
                dict(kind='known-start',**interval_obj((p,None),offset)) for p in audio['openStarts']]
                + [dict(kind='known-release',**interval_obj((None,p),offset)) for p in audio['openReleases']])
        counts[k] = tally
        junctions[k] = dict(rate=rate,masterOffset=offset,coordinates='excerpt-local',pairs=pairs)
        print(k,dict(tally),flush=True)
    save(out/'hierarchy.json',dict(schema='protoke.research.hierarchical-timing/1',
                                  clock='integer master samples', clips=results))
    save(out/'junctions.json',junctions)
    save(out/'hierarchy-cost.json',dict(seconds=time.perf_counter()-t0,
        peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))

    def proposal_seconds(k, threshold):
        original,pairs,rate,offset = hot[k]
        moved = apply_pairs(original,pairs,rate,threshold)
        # When a sample is unchanged, retain its original seconds for E18-comparable scoring.
        return np.where(moved==original,rows[k]['before'],(moved+offset)/rate)

    def measures(keys, threshold):
        return summary([measure(rows[k],proposal_seconds(k,threshold)) for k in keys])
    dev = SPLITS['development']
    base = summary([measure(rows[k],rows[k]['before']) for k in dev])
    sweep = {str(q):measures(dev,q) for q in MARGINS}
    limit = max(1,int(.01*(base['tied']-base['timing'][100]['word'])))
    def objective(q):
        m = sweep[str(q)]['timing']
        if q<math.inf and (m[100]['work']>=base['timing'][100]['work'] or
                          m[100]['wordLost']>limit or m[200]['wordLost']>0):
            return (math.inf,math.inf)
        return (m[100]['work']+2*m[100]['wordLost']+5*m[200]['wordLost'],sweep[str(q)]['changed'])
    margin = min(MARGINS[::-1],key=objective)
    benchmark, per_song, shape, differences = {},{},{},{}
    for k,row in rows.items():
        original,pairs,rate,offset = hot[k]
        trial = dict(native=row['before'],E13=row['final']['E13'],E18=row['final']['pronunciation'],
                     A=row['before'],B=row['before'],
                     Cproposal=proposal_seconds(k,0), Caccepted=proposal_seconds(k,margin))
        per_song[k] = {key:measure(row,values)[0] for key,values in trial.items()}
        for name,values in trial.items():
            shape.setdefault(name,{})[k] = relation_report(original,np.rint(values*rate).astype(int)-offset,
                                                           row,rate,offset)
        for part,keys in SPLITS.items():
            if k in keys:
                for tag,values in trial.items():
                    benchmark.setdefault(part,{}).setdefault(tag,[]).append(measure(row,values))
        differences[k] = dict(rate=rate,proposal=np.rint(trial['Cproposal']*rate).astype(int),
                              accepted=np.rint(trial['Caccepted']*rate).astype(int))
        for i,is_locked in enumerate(word_locks(row['pipeline'])):
            if is_locked:
                np.testing.assert_array_equal(differences[k]['accepted'][i],original[i]+offset)
    totals = Counter()
    for item in counts.values():
        totals.update(item)
    save(out/'word-benchmark.json',dict(developmentSweep=sweep,selectedMargin=None if math.isinf(margin)
        else margin,splits={k:{m:summary(v) for m,v in group.items()} for k,group in benchmark.items()},
        perSong=per_song,relations=shape,coverage=dict(perSong=counts,total=totals)))
    save(out/'word-proposals.json',differences)
    print('Junction margin',margin)


if __name__ == '__main__':
    tracks(Path(sys.argv[1]), inputs(E18))
