"""Preservation and regression cases on existing digital and natural acoustic fixtures."""
from pathlib import Path
import resource
import sys
import time
import numpy as np
from acoustics18 import Models, analyse
from continuity import Model, direct, measure
from edges import adaptive
from groups19 import Evidence, Window
from sound_inputs import R, read, save
from sound_score import assign
from states import make_row
import soundfile as sf

E18 = R/'runs/e18'
E17 = R/'runs/e17'
E16 = R/'runs/e16'

CASES = {
    'eeps':('Poor Decision',40,49),
    'yodel':('Single File',58.8,63.8),
    'slow':('Verdict Garbage',207,217),
    'firework':('Maybe One More',121.6,124.25),
    'repeats':('Maybe One More',195,205),
    'chant':('The Courtesy Forecast invented-language chant',289,312),
    'objections':('Poor Decision rhythmic chops and objections',196,205),
}


def record_case(label, origin, end, rate, local, extra, pitch, source, note):
    return dict(name=label,masterRate=rate,span=[round(origin*rate),round(end*rate)],
                articulationCandidates=[round(origin*rate)+s for s in local],
                restartAlternatives=[round(origin*rate)+s for s in extra],
                pitchMovements=[round(origin*rate)+s for s in pitch],lyrics=None,
                provenance=source,qualification=note)


def main(out):
    start = time.perf_counter()
    previous = read(E17/'controls.json')
    catalogue = {}
    seen = read(E18/'nonlexical.json')
    hierarchy = read(out/'hierarchy.json')['clips']
    preservation = {}
    for k,row in hierarchy.items():
        events = {e['id']:e for e in row['events']}
        base = read(E18/f'{k}.acoustic.json')
        assert len(base['candidates'])==len(events)
        for u in base['candidates']:
            e = events[u['id']]
            assert (e['startSample'],e['endSample'])==(u['start']+base['masterOffset'],u['end']+base['masterOffset'])
        if k not in seen['clips']:
            continue
        pocket = seen['clips'][k]
        matches = pocket['results']['independentProtected']['matches']
        by_span = {(e['startSample']-base['masterOffset'],e['endSample']-base['masterOffset']):e
                   for e in events.values()}
        associated=sum(bool(by_span[tuple(q)]['associationWordIds']) for q in matches.values())
        preservation[k] = dict(reference=len(pocket['reference']),fullyPreserved=len(matches),
                              unassigned=len(matches)-associated,associatedHypothesis=associated)
    for k,(label,song_start,song_end) in CASES.items():
        v = previous['passages'][k]
        catalogue[k] = record_case(label,song_start,song_end,48000,v['state'],v['new'],v['pitch'],
            f'e17/controls.json#{k}','Observed candidate counts. No exhaustive sound-event reference.')
    slow = catalogue['slow']
    slow_stats = dict(window=[209.,215.],state=sum(209*48000<s<215*48000 for s in slow['articulationCandidates']),
                      extra=sum(209*48000<s<215*48000 for s in slow['restartAlternatives']),
                      pitch=sum(209*48000<s<215*48000 for s in slow['pitchMovements']))
    chant = read(R/'runs/e10/chant.json')
    recurrence = read(E16/'language.json')['recurrence']
    catalogue['chant']['repeat'] = dict(prior=chant['performed'][-1],hypothesis=recurrence['best'],
        status='Repeated line confirmed by lyric author. Second occurrence time remains unresolved.')
    # The repeated No control has human word-level bounds and an unforced acoustic path.
    clip = read(E18/'03.acoustic.json')
    origin = clip['masterOffset']
    rate = clip['rate']
    ann = read(next((R/'corpora/annotation-e3').glob('03*/*annotations.json')))
    bounds = [(u['masterStartSample'],u['masterEndSample']) for u in ann['events']
              if u['source']=='lead' and u['text'].strip(' .,!?').lower()=='no']
    assert len(bounds)==3
    begin,end = 202.3,205.
    near = [u for u in clip['candidates'] if begin*rate<=u['start']+origin<=end*rate]
    selected = [(u['start']+origin,u['end']+origin) for u in near if u['selected']]
    loose = [(u['start']+origin,u['end']+origin) for u in near]
    catalogue['no'] = dict(name='Now or Later repeated No',masterRate=rate,span=[round(begin*rate),round(end*rate)],
        reference=bounds,selected=selected,pool=loose,
        selectedAttackHits=len(assign([a for a,_ in selected],[a for a,_ in bounds],.03*rate)),
        selectedCompleteHits=len(assign(selected,bounds,.03*rate)),
        poolCompleteHits=len(assign(loose,bounds,.03*rate)),lyrics=None,provenance='E3 and E18')
    real_reference = read(R/'runs/e13/controls.json')['cases']
    catalogue['pseudo'] = dict(name='Maybe One More pseudo-Polish',masterRate=48000,span=[178*48000,189*48000],
        lyrics=None, prior=real_reference.get('pseudo'),provenance='E13 archived case audit and E12 cached spectrum',
        qualification='Unlinked events are observations. No invented pronunciation or verified event count.')
    models = Models()
    ongoing = Model()
    raw_cases = out/'natural'
    raw_cases.mkdir()
    performance = {}
    # Use existing registered lane excerpts. Neither vocal tokens nor words enter this pass.
    for key in ('overlap','chops'):
        meta = read(R/f'runs/e11/{key}.clip.json')
        for lane in meta['lanes']:
            tag = f'{key}-{lane["role"]}'
            pth = R/f'runs/e11/{key}.{lane["role"]}.wav'
            if not pth.is_file():
                continue
            tick = time.perf_counter()
            y,rate = sf.read(pth,dtype='float32')
            if y.ndim>1:
                y=y.mean(1)
            t,x,_ = measure(y,rate)
            direct_p = direct(x)
            z = ongoing(x,direct_p)
            row = make_row(dict(t=t,x=x,p=direct_p,z=z,a=adaptive(x,direct_p,z),sr=rate,frames=len(y)))
            mid = time.perf_counter()
            observed, traces = analyse(row,models)
            observed['masterOffset'] = lane['originSample']
            observed['lane'] = lane['role']
            save(raw_cases/f'{tag}.json',observed)
            np.savez_compressed(raw_cases/f'{tag}.npz',x=x,p=direct_p,**traces)
            performance[tag] = dict(audioSeconds=len(y)/rate,featureSeconds=mid-tick,
                                    inferenceAndSaveSeconds=time.perf_counter()-mid)
            catalogue[tag] = dict(name=tag.replace('-',' '),masterRate=rate,
                span=[lane['originSample'],lane['originSample']+len(y)],lyrics=None,
                protectedCount=sum(u['selected'] for u in observed['candidates']),
                independentCount=len(observed['candidates']),
                provenance=f'E11 {key} {lane["role"]} registered lane, analysed by E18 stack',
                qualification='Acoustic candidates. No verified source separation or word assignments.')
    digital = previous['digital']
    marked = {k:dict(**v, unmatchedStarts=v['n']-v['matched']) for k,v in digital.items()}
    save(out/'controls.json',dict(preservation=preservation,cases=catalogue,digital=marked,
        sustained={k:{m:len(s) for m,s in v.items()} for k,v in previous['sustain'].items()},
        realSustained=slow_stats,
        crossed=previous['crossed']))
    save(out/'control-cost.json',dict(seconds=time.perf_counter()-start, raw=performance,
        peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
