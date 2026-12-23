"""Reconstruct local word hypotheses after acoustic segmentation. No listener data."""
import re
from collections import Counter
from difflib import SequenceMatcher
from functools import lru_cache
import numpy as np
from sound_inputs import W, save, read


def words(s):
    return re.findall("[a-z]+(?:'[a-z]+)*",s.lower().replace("’","'"))


def ctc(lp,vocab):
    current = []
    result = []
    prev = None
    def flush():
        for tok in words(''.join(x[0] for x in current)):
            result.append(dict(word=tok, start=current[0][1], end=current[-1][1]+20,
                               confidence=float(np.mean([x[2] for x in current]))))
        current.clear()
    for i,k in enumerate(lp.argmax(1)):
        if k and k!=prev:
            if vocab[k] in ('|','<unk>'):
                flush()
            else:
                current.append((vocab[k],i*20-2000,float(np.exp(lp[i,k]))))
        prev = k
    flush()
    return result


@lru_cache(120000)
def sim(a,b):
    if a==b:
        return 1.
    return SequenceMatcher(None,a,b,autojunk=False).ratio()


def passage(tokens, sheet):
    # Local alignment. Either side may advance alone. Free passage start/end.
    d = np.zeros((len(tokens)+1,len(sheet)+1))
    path = np.zeros_like(d,int)
    for i,tok in enumerate(tokens,1):
        for j,word in enumerate(sheet,1):
            c = sim(tok,word)
            options = (0., d[i-1,j-1]+(2.2 if c==1 else 3*c-1.85),
                       d[i-1,j]-.85,d[i,j-1]-.85)
            d[i,j] = max(options)
            path[i,j] = options.index(d[i,j])
    i,j = np.unravel_index(d.argmax(),d.shape)
    pairs, skipped = {}, []
    while path[i,j]:
        step = path[i,j]
        if step==1:
            pairs[int(i-1)] = int(j-1)
        elif step==3:
            skipped.append((int(i),int(j-1)))
        i -= step!=3
        j -= step!=2
    return pairs, skipped[::-1], float(d.max())


def attach(tokens, units, sr):
    # Link by acoustic overlap with CTC emission windows. Unknown gaps stay unassigned.
    evidence = [[] for _ in tokens]
    loose = []
    for u in units:
        a = u['start']*1000/sr
        b = u['end']*1000/sr if u['end'] is not None else a
        costs = [max(0,t['start']-b,a-t['end'])+.05*abs(a+b-t['start']-t['end'])
                 for t in tokens]
        if not costs or min(costs)>70:
            loose.append(u['id'])
        else:
            evidence[int(np.argmin(costs))].append(u)
    return evidence,loose


def reconstruct(tokens, units, sr, sheet):
    raw = [t['word'] for t in tokens]
    pairs,skips,score = passage(raw,sheet)
    links,loose = attach(tokens,units,sr)
    reliable = sum(sim(raw[i],sheet[j])>=.8 for i,j in pairs.items())>=2 and score>=4
    rows = []
    for i,(token,events) in enumerate(zip(tokens,links)):
        if not (token['start']<2400 and token['end']>0):
            continue
        a = raw[i]
        j = pairs.get(i)
        b = sheet[j] if j is not None and reliable else None
        similarity = sim(a,b) if b else 0
        repeat = i>0 and raw[i-1]==a
        fragment = len(a)<=3 and i+1<len(raw) and raw[i+1].startswith(a) and raw[i+1]!=a
        editable = b and not repeat and not fragment and a!=b
        prior = b if editable and similarity>=.55 else a
        sounds = [q['sound'] for q in events if 'sound' in q]
        # Use the acoustic sequence as weak evidence. Never insert an unobserved lyric.
        breath = bool(sounds) and all(q['probability'].get('breath',0)>=.55 for q in sounds)
        hints = [q['literal'].lower().split('/')[0] for q in sounds if q['strength']>=.15]
        hints = [s for s in hints if re.fullmatch('[a-z]{1,10}',s) and s!='inhalation']
        hint = ''.join(hints)
        advantage = sim(hint,b)-sim(hint,a) if hint and b else 0
        support = bool(sounds) and not breath
        acoustic = b if (editable and support and similarity>=.40 and
                         similarity+.35*advantage>=.55) else a
        rows.append(dict(**token, lyric=b, position=j if b else None, contextual=prior,
                         reconstruction=acoustic, occurrenceIds=[q['id'] for q in events],
                         hint=hint, support=support, possibleRepeat=repeat, possibleFragment=fragment,
                         status='breath-conflict' if breath else 'linked' if support else 'asr-only'))
    omitted = [dict(position=j,token=sheet[j],state='skip-or-unheard')
               for i,j in skips if reliable and i<len(tokens) and
               tokens[i-1]['end']>=0 and tokens[i]['start']<2400]
    return dict(words=rows,unlinked=loose,possibleSkips=omitted,passageScore=score,
                contextualSupport=reliable)


def main():
    vocab = read(W/'vocab.json')
    out = {}
    for name,r in read(W/'acoustic.json').items():
        with np.load(W/f'{name}.npz') as f:
            tokens = ctc(f['lp'],vocab)
        sheet = words(' '.join(read(W/(r['song']+'.json'))))
        out[name] = reconstruct(tokens,r['units'],r['sr'],sheet)
    save(W/'language.json',out)


if __name__ == '__main__':
    main()
