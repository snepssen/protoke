"""Cross-fit endpoint acceptance on the original development songs."""
from pathlib import Path
import math
import sys
import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from evaluate18 import inputs, measure, summary, SPLITS
from sound_inputs import read, save

THRESHOLDS = (0., .02, .04, .06, .08, .10, .15, .20, math.inf)


def options(out, rows, base):
    feature = {}
    for k,row in rows.items():
        with np.load(out/f'{k}.evidence.npz') as data:
            t = data['samples']
            c = data['curves']
            state = data['state']
            coherence = data['coherence']
        pipeline = row['pipeline']
        rate,offset = pipeline['rate'],pipeline['masterOffset']
        start = row['final'][base]
        acoustic = read(out/f'{k}.acoustic.json')
        addresses = [sorted(set(acoustic[open_key]) | {u[bound] for u in acoustic['candidates']})
                     for bound,open_key in [('start','openStarts'),('end','openReleases')]]
        feature[k] = {}
        gold = {i:row['official'][j] for i,j in row['links']}
        for i,w in enumerate(row['native']):
            if pipeline['pronunciations'][i]['fixed']:
                continue
            for axis,key in enumerate(('start','end')):
                old = start[i,axis]
                word_left,word_right = start[i]
                desired = (old*rate-offset)
                base_frame = min(len(t)-1,t.searchsorted(desired))
                local = []
                for mode in ('acoustic','pronunciation'):
                    new = row['final'][mode][i,axis]
                    if .012 <= abs(new-old) <= .19:
                        local.append(new)
                edge = np.array(addresses[axis])
                edge = edge[(edge>=desired-.13*rate) & (edge<=desired+.13*rate) &
                            (abs(edge-desired)>=.012*rate)]
                idx = t.searchsorted(edge).clip(0,len(t)-1)
                ranking = np.argsort(-(c[idx,axis]-.28*abs(edge-desired)/(.13*rate)),kind='stable')
                local += [(edge[j]+offset)/rate for j in ranking[:4] if c[idx[j],axis]>.25]
                for new in sorted(set(local)):
                    j = min(len(t)-1,t.searchsorted(new*rate-offset))
                    other_delta = row['final']['pronunciation'][i,axis]-old
                    next_start = start[i+1,0] if i+1<len(start) else word_right+.6
                    prev_end = start[i-1,1] if i else word_left-.6
                    vector = np.r_[old-new,abs(old-new),word_right-word_left,
                        word_left-prev_end,next_start-word_right,new-prev_end,next_start-new,
                        c[base_frame],c[j],c[j]-c[base_frame],state[base_frame],state[j],
                        coherence[base_frame],coherence[j],
                        old-row['before'][i,axis],other_delta,
                        abs(row['final']['pronunciation'][i,axis]-new),
                        abs(row['final']['acoustic'][i,axis]-new),
                        pipeline['modes']['pronunciation'][i]['margin'],len(w['text']),
                        w.get('timing')=='asr']
                    if i in gold:
                        was = abs(old-gold[i][key])>.1
                        now = abs(new-gold[i][key])>.1
                        outcome = int(was)-int(now)
                    else:
                        outcome = None
                    feature[k].setdefault((i,axis),[]).append((new,vector,outcome))
    return feature


def fit(rows):
    x,y = zip(*[(vec,target) for row in rows for seq in row.values() for _,vec,target in seq
                if target is not None])
    model = make_pipeline(StandardScaler(),LogisticRegression(C=.22,max_iter=400)).fit(x,y)
    assert list(model.classes_)==[-1,0,1]
    return model


def rankings(feature, models):
    result = {}
    for axis,model in enumerate(models):
        keyed = [(key, new, vector) for key,seq in feature.items() if key[1]==axis for new,vector,_ in seq]
        if not keyed:
            continue
        scores = model.predict_proba([q[2] for q in keyed])
        for (key,new,_),score in zip(keyed,scores):
            utility = score[2]-2*score[0]
            prev = result.get(key)
            if prev is None or utility>prev[1]:
                result[key] = (new,utility)
    return result


def apply(row, base, ranked, threshold):
    start = row['final'][base]
    value = start.copy()
    for (i,axis),(new,utility) in sorted(ranked.items(),key=lambda item:-item[1][1]):
        if utility < threshold:
            continue
        a,b = value[i]
        if axis==0:
            previous = value[i-1,1] if i else min(a,new)-.1
            floor = max(0, start[i-1,1]-start[i,0]) if i else 0
            valid = b-new >= .042 and previous-new <= floor+.025
        else:
            following = value[i+1,0] if i+1<len(start) else max(b,new)+.1
            cap = max(0,start[i,1]-start[i+1,0]) if i+1<len(start) else 0
            valid = new-a >= .042 and new-following <= cap+.025
        if valid:
            value[i,axis] = new
    return value


def main(out):
    rows = inputs(out)
    results, paths = {}, {}
    for base in ('native','E13'):
        data = options(out,rows,base)
        dev = SPLITS['development']
        held = SPLITS['evaluation']
        ranked = {}
        for k in dev+held:
            training = [j for j in dev if j!=k]
            models = [fit([{key:v for key,v in data[j].items() if key[1]==axis}
                           for j in training]) for axis in (0,1)]
            ranked[k] = rankings(data[k],models)
        sweep = {}
        for threshold in THRESHOLDS:
            sweep[str(threshold)] = summary([measure(rows[k],apply(rows[k],base,ranked[k],threshold),rows[k]['final'][base])
                                             for k in dev])
        def objective(q):
            record = sweep[str(q)]
            x = record['timing']
            return x[100]['work']+2*x[100]['wordLost']+3*x[200]['wordLost'],x[100]['wordLost'],record['changed']
        threshold = min(THRESHOLDS[::-1],key=objective)
        paths[base] = {k:apply(rows[k],base,ranked[k],threshold) for k in dev+held}
        result = {part:summary([measure(rows[k],paths[base][k],rows[k]['final'][base]) for k in keys])
                  for part,keys in SPLITS.items()}
        result.update(developmentSweep=sweep, threshold=None if math.isinf(threshold) else threshold)
        result['byTrack'] = {k:measure(rows[k],paths[base][k],rows[k]['final'][base])[0] for k in dev+held}
        results[base] = result
    save(out/'gated-paths.json',paths)
    save(out/'gate.json',results)
    print('Cross-fitted correction gate evaluated',flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
