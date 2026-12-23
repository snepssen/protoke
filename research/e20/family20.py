"""Small recording-held-out probes for the known rare-family confusions."""
from collections import Counter
import resource
import sys
import time
from pathlib import Path
import numpy as np
from sklearn.discriminant_analysis import LinearDiscriminantAnalysis
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
from attributes import FAMILIES, bank, describe, pool
from sound_inputs import R, read, save
from sound_learn import anchor
from states import load_rows

CONTRASTS = (('nasal','vowel'),('closure','noise'))


def examples(row, bounds):
    a,b=bounds
    acquired=bank(row)
    i,j=row['t'].searchsorted([a,b])
    pools=pool(row,acquired,a,b)
    # Centre levels and multi-scale continuity summarise whether the evidence is
    # a continuing vowel, a short release or a long noisy transition.
    piece=row['features'][i:max(i+1,j)]
    scale=np.r_[piece.mean(0),piece.std(0)]
    with_harmonic=np.r_[pools['short'],pools['envelope'],pools['contrast'],scale,pools['harmonic']]
    return np.r_[pools['short'],pools['envelope']],with_harmonic


def main(out):
    start=time.perf_counter()
    labels=load_rows()
    frozen={(q['clip'],str(q['id'])):q for q in read(R/'runs/e16/cues.json')}
    material=[]
    for k,row in labels.items():
        for e in row['events']:
            f=anchor(e['label'])
            if f not in FAMILIES or e['uncertain']:
                continue
            base,full=examples(row,(e['start'],e['end']))
            record=frozen[(k,str(e['id']))]
            material.append(dict(k=k,event=e['id'],family=f,song=row['song'],
                  old=record['probabilities'],predicted=record['predicted'],spectral=base,trajectory=full))
    probes={}
    for pair in CONTRASTS:
        target=[p for p in material if p['family'] in pair]
        predictions={'E16-pair':[],'spectral':[],'trajectory':[]}
        audit=[]
        for song in sorted({p['song'] for p in target}):
            training=[p for p in target if p['song']!=song]
            test=[p for p in target if p['song']==song]
            for p in test:
                predictions['E16-pair'].append((p['family'],max(pair,key=lambda k:p['old'][k])))
            for feature in ('spectral','trajectory'):
                model=make_pipeline(StandardScaler(),LinearDiscriminantAnalysis(
                      solver='lsqr',shrinkage='auto',priors=np.array([.5,.5])))
                model.fit([p[feature] for p in training],[p['family'] for p in training])
                for p,label in zip(test,model.predict([p[feature] for p in test])):
                    predictions[feature].append((p['family'],label))
                    audit.append(dict(clip=p['k'],id=p['event'],reference=p['family'],predicted=label,feature=feature))
        probes['-'.join(pair)] = dict(methods={k:describe(p) for k,p in predictions.items()},
                                       counts=Counter(p['family'] for p in target),predictions=audit)
    e16=describe([(p['family'],p['predicted']) for p in material])
    assert e16['n']==175 and e16['correct']==144
    save(out/'families.json',dict(frozenMulticlass=e16,oraclePairwise=probes,
         limitation='Reference spans and a known two-family choice. No end-to-end classifier replacement.'))
    save(out/'family-cost.json',dict(seconds=time.perf_counter()-start,
                                    peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
