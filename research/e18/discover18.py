"""Measure non-word and fragment timing on the original hand-reviewed excerpts."""
from collections import Counter, defaultdict
from pathlib import Path
import sys
import numpy as np
from lattice18 import group, phones
from sound_inputs import R, read, save
from sound_score import assign
from acoustics18 import TRACKS


def main(out):
    data = {}
    totals = defaultdict(Counter)
    for k in TRACKS:
        annotation = read(next((R/'corpora/annotation-e3').glob(k+'*/*annotations.json')))
        layer = read(out/f'{k}.acoustic.json')
        rate,offset = layer['rate'],layer['masterOffset']
        reference = [e for e in annotation['events'] if e.get('confirmed') and
                     not e.get('uncertain') and e['source'] in ('lead','both') and
                     e['kind'] in {'repeat','partial','vocalise'}]
        if not reference:
            continue
        truth = [(round(e['songStart']*rate)-offset,round(e['songEnd']*rate)-offset) for e in reference]
        intervals = [(u['start'],u['end']) for u in layer['candidates']]
        modes = dict(independentPool=intervals, independentProtected=[
            (u['start'],u['end']) for u in layer['candidates'] if u['selected']],
            continuous=layer['regions'])
        aligned = read(out/f'{k}.alignment.json')
        modes['pronunciationLinks'] = sorted({
            (u['start'],u['end']) for w in aligned['modes']['pronunciation'] for u in w['groups']
            if u['occurrenceId'] is not None})
        uniform = []
        raw = aligned['rawNative']
        for w in raw:
            n = len(group(phones(w['text'])))
            cut = np.linspace(w['start']*rate-offset,w['end']*rate-offset,n+1).round().astype(int)
            uniform.extend(zip(cut,cut[1:]))
        modes['uniformWithinWords'] = uniform
        modes['nativeWords'] = [(round(v['start']*rate)-offset,round(v['end']*rate)-offset) for v in raw]
        results = {}
        for tag, spans in modes.items():
            hits = assign(spans,truth,.03*rate)
            on = assign([a for a,_ in spans],[a for a,_ in truth],.03*rate)
            off = assign([b for _,b in spans],[b for _,b in truth],.03*rate)
            c = dict(proposals=len(spans),reference=len(truth),intervals=len(hits),starts=len(on),ends=len(off),
                vocalisationHits=sum(reference[j]['kind']=='vocalise' for j in hits),
                repeatHits=sum(reference[j]['kind']=='repeat' for j in hits))
            totals[tag].update(c)
            results[tag] = dict(**c, matches={j:spans[i] for j,i in hits.items()})
        data[k] = dict(reference=reference,results=results)
    save(out/'nonlexical.json',dict(totals=totals,clips=data))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
