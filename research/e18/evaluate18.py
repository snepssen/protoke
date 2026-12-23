"""Measure correction workload on locked human-timed recordings."""
from collections import Counter
from pathlib import Path
import math
import sys
import numpy as np
from e4_reconcile import reference
from e5_score import score, lexical
from sound_inputs import R, read, save
from align18 import AcousticWindow
from lattice18 import group_alignment

TRACKS = [f'{i:02}' for i in range(1,9)]
SPLITS = dict(development=TRACKS[:5], evaluation=TRACKS[5:])
MARGINS = (0., .12, .24, .36, .50, .75, 1., math.inf)
TOLERANCES = (30,50,100,200,500)


def inputs(out):
    old = {}
    for part in ('dev','evaluation'):
        old.update(read(R/f'runs/e13/{part}-selected.json'))
    rows = {}
    for k in TRACKS:
        ann = read(next((R/'corpora/annotation-e3').glob(k+'*/*annotations.json')))
        # Keep backing-only words outside the main lead-lane comparison.
        ann['events'] = [e for e in ann['events'] if e.get('confirmed') and not e.get('uncertain')]
        official = [r for r in reference(ann) if r['sources'] & {'lead','both'}]
        pipeline = read(out/f'{k}.alignment.json')
        raw = pipeline['rawNative']
        prior = score(raw,official)
        links = [(i,j) for i,j in sorted(prior['pairs']) if prior['classes'][j] in ('exact','normalised')]
        before = np.array([[w['start'],w['end']] for w in raw])
        final = {name:(np.array([[v['start'],v['end']] for v in rows])+pipeline['masterOffset'])/
                 pipeline['rate'] for name,rows in pipeline['modes'].items()}
        final['native'] = before
        final['E13'] = np.array([[q['startSample']/q['rate'],q['endSample']/q['rate']] for q in old[k]])
        assert all(q['index']==i for i,q in enumerate(old[k]))
        rows[k] = dict(ann=ann, official=official, native=raw, priors=prior, links=links,
                       before=before, final=final,pipeline=pipeline)
    return rows


def guarded(row, mode, threshold):
    a = row['before']
    candidate = row['final'][mode]
    evidence = row['pipeline']['modes'][mode]
    if math.isinf(threshold):
        return a.copy()
    accept = np.array([not w['prior'] and w['margin']>=threshold for w in evidence])
    result = np.where(accept[:,None],candidate,a)
    # Reject only newly created crossings or extra overlap resulting from partial acceptance.
    for i in range(1,len(a)):
        original_overlap = max(0,a[i-1,1]-a[i,0])
        if (result[i-1,1]-result[i,0]>original_overlap+.035 or
            result[i,0]-result[i-1,0]<min(0,a[i,0]-a[i-1,0])):
            if accept[i-1]:
                result[i-1] = a[i-1]
            if accept[i]:
                result[i] = a[i]
    return result


def percentile(errors):
    return [float(v) for v in np.percentile(np.abs(errors),[50,90,95])] if len(errors) else None


def measure(row, path, relative=None):
    links = row['links']
    indices = [i for i,j in links]
    gold = np.array([[row['official'][j][axis] for axis in ('start','end')] for i,j in links])
    prior = row['before'] if relative is None else relative
    native = prior[indices]
    guess = path[indices]
    err = (guess-gold)*1000
    before = (native-gold)*1000
    keep = row['priors']['occurrence_fix']
    stats = dict(ref=len(row['official']), hypotheses=len(path), tied=len(links), occurrence=keep,
                 timing={})
    for ms in TOLERANCES:
        wrong = np.abs(err)>ms
        old = np.abs(before)>ms
        stats['timing'][ms] = dict(work=keep+int(wrong.any(1).sum()),
            word=int(wrong.any(1).sum()), onset=int(wrong[:,0].sum()), release=int(wrong[:,1].sum()),
            wordLost=int((wrong.any(1)&~old.any(1)).sum()), wordGained=int((~wrong.any(1)&old.any(1)).sum()),
            onsetLost=int((~old[:,0]&wrong[:,0]).sum()), onsetGained=int((old[:,0]&~wrong[:,0]).sum()),
            releaseLost=int((~old[:,1]&wrong[:,1]).sum()), releaseGained=int((old[:,1]&~wrong[:,1]).sum()))
    stats['changed'] = int((abs(path-prior)>.001).any(1).sum())
    return stats,err


def summary(data):
    counts = Counter()
    tolerances = {ms:Counter() for ms in TOLERANCES}
    for st, _ in data:
        counts.update({k:v for k,v in st.items() if k!='timing'})
        for ms in TOLERANCES:
            tolerances[ms].update(st['timing'][ms])
    timing = np.concatenate([error for _,error in data])
    return dict(**counts,timing=tolerances,startErrorMs=percentile(timing[:,0]),
                endErrorMs=percentile(timing[:,1]))


def main(out):
    rows = inputs(out)
    sweeps = {}
    choice = {}
    for mode in ('acoustic','pronunciation'):
        potential = {}
        for margin in MARGINS:
            st = summary([measure(rows[k],guarded(rows[k],mode,margin)) for k in SPLITS['development']])
            potential[str(margin)] = st
        def loss(threshold):
            v = potential[str(threshold)]
            t = v['timing']
            return (t[100]['work']+2*t[100]['wordLost']+5*t[200]['wordLost'],
                    t[100]['wordLost'],v['changed'])
        chosen = min(reversed(MARGINS),key=loss)
        choice[mode] = chosen
        sweeps[mode] = potential
    result, output, detail = {}, {}, {}
    effective = {}
    for k,row in rows.items():
        paths = {**row['final']}
        for mode, margin in choice.items():
            paths[mode+'Reviewed'] = guarded(row,mode,margin)
        effective[k] = paths
        rate = row['pipeline']['rate']
        transcribed = []
        acoustic_layer = read(out/f'{k}.acoustic.json')
        with np.load(out/f'{k}.evidence.npz') as acoustic_trace:
            window = AcousticWindow(acoustic_layer,acoustic_trace)
        linked_ids = set()
        proposals = row['pipeline']['modes']['pronunciation']
        for i,(before,after) in enumerate(zip(row['before'],paths['pronunciationReviewed'])):
            word = row['native'][i]
            start,end = [round(x*rate)-window.offset for x in after]
            use_new = np.all(abs(after-paths['pronunciation'][i])<.00003)
            clear = row['pipeline']['pronunciations'][i]['lattice'][0]
            if use_new:
                groups = proposals[i]['groups']
            else:
                _,groups = group_alignment(clear['groups'],window.nearby(start-.02*rate,end+.02*rate),
                                           start,end,rate)
            linked_ids.update(g['occurrenceId'] for g in groups if g['occurrenceId'] is not None)
            transcribed.append(dict(id=i,text=word['text'],startSample=round(after[0]*rate),
                endSample=round(after[1]*rate),priorStartSample=round(before[0]*rate),
                priorEndSample=round(before[1]*rate), proposed=bool(np.any(abs(before-after)>.001)),
                selectedRoute=proposals[i]['route'] if use_new else clear['kind'],
                internalGroupStatus='hypothesis',groups=groups))
        output[k] = dict(rate=rate,masterOffset=row['pipeline']['masterOffset'],words=transcribed,
            unassignedOccurrenceIds=[u['id'] for u in acoustic_layer['candidates'] if u['id'] not in linked_ids],
            unresolvedWordAlternatives=row['pipeline']['missingWordAlternatives'])
        detail[k] = {}
        for mode, path in paths.items():
            st,err = measure(row,path)
            hyp = [dict(w,start=float(a),end=float(b)) for w,(a,b) in zip(row['native'],path)]
            historical = score(hyp,row['official'])
            st.update(rematchedWork100=historical['word_fix_100'],startErrorMs=percentile(err[:,0]),
                      endErrorMs=percentile(err[:,1]))
            detail[k][mode] = st
    for part,tracks in SPLITS.items():
        result[part] = {}
        for mode in effective[tracks[0]]:
            s = summary([measure(rows[k],effective[k][mode]) for k in tracks])
            s['rematchedWork100'] = sum(detail[k][mode]['rematchedWork100'] for k in tracks)
            result[part][mode] = s
    save(out/'karaoke.json',dict(schema='protoke.research.karaoke/1',clips=output))
    save(out/'benchmark.json',dict(splits=result,tracks=detail,developmentSweep=sweeps,
        frozenMargin={k:None if math.isinf(v) else v for k,v in choice.items()}))
    print('Karaoke evaluation complete',flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
