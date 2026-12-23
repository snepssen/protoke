"""Use acoustic occurrences as optional support for contextual word hypotheses."""
from collections import Counter
import numpy as np
from sound_inputs import W,read,save
from sound_decode import ctc,words,sim,reconstruct
from sound_score import lcs


def split_token(row,sheet,units,rate):
    position=row['position']
    if position is None or row['possibleFragment'] or row['possibleRepeat']:
        return []
    raw=row['word']
    possible=[]
    for n in (2,3):
        for j in range(max(0,position-n+1),min(position+1,len(sheet)-n+1)):
            seq=sheet[j:j+n]
            fused=''.join(seq)
            fit=sim(raw,fused)
            if any(len(w)<2 for w in seq[1:]) or fit<.85 or fit<sim(raw,sheet[position])+.035:
                continue
            # This is contextual character geometry. An actual acoustic onset
            # near each internal cut supplies temporal support, not identity.
            duration=row['end']-row['start']
            cuts=[row['start']+len(''.join(seq[:k]))*duration/len(fused) for k in range(1,n)]
            evidence=[]
            for cut in cuts:
                inner=[u for u in units if u['end'] is not None and
                       row['start']+8 < u['start']*1000/rate < row['end']+20 and
                       abs(u['start']*1000/rate-cut)<=55]
                if not inner:
                    break
                chosen=min(inner,key=lambda u:abs(u['start']*1000/rate-cut))
                evidence.append(chosen)
            if len(evidence)==len(cuts) and len({u['id'] for u in evidence})==len(cuts):
                possible.append(dict(tokens=seq,positions=list(range(j,j+n)),similarity=fit,
                    approximateCutsMs=cuts,cutOccurrences=[u['id'] for u in evidence],
                    decision='alternative',basis='character fit and internal attacks'))
    return sorted(possible,key=lambda h:(-h['similarity'],len(h['tokens'])))


def evaluate_language(out,refs,variants):
    baseline=read(W/'language.json')
    vocab=read(W/'vocab.json')
    phrase=read(W/'phrases.json')
    corpus={}
    for name,r in variants.items():
        song=refs[name]['song']
        sheet=words(' '.join(read(W/(song+'.json'))))
        with np.load(W/f'{name}.npz') as data:
            tokens=ctc(data['lp'],vocab)
        tracks={}
        for tag in (k for k in r['branches'] if k in ('joint','release','recover','prior','selective')):
            units=r['branches'][tag]['units']
            rows=reconstruct(tokens,units,r['rate'],sheet)
            skips=rows['possibleSkips']
            for row in rows['words']:
                row['alternatives']=split_token(row,sheet,units,r['rate'])
                row['displayHypothesis']=row['reconstruction']
            for skip in skips:
                j=skip['position']
                left=[w['end'] for w in rows['words'] if w['position'] is not None and w['position']<j]
                right=[w['start'] for w in rows['words'] if w['position'] is not None and w['position']>j]
                if left and right:
                    a,b=max(left),min(right)
                    skip['acousticCandidates']=[u['id'] for u in units
                        if u['end'] is not None and a<=u['start']*1000/r['rate']<=b]
                skip['status']='unresolved'
            tracks[tag]=rows
        corpus[name]=dict(song=song,referencePhrase=phrase.get(name),asrE13=baseline[name],E14=tracks,
                          timing='CTC emission windows in local milliseconds')
    summaries={}
    branches = list(next(iter(corpus.values()))['E14'])
    acoustic_branch = 'selective' if 'selective' in branches else 'release'
    for branch in ('asr','sheet','e13',*branches,'fused'):
        score=Counter()
        details={}
        for name,value in corpus.items():
            ref=value['referencePhrase']
            if branch in ('asr','sheet','e13'):
                rows=value['asrE13']['words']
                key={'asr':'word','sheet':'contextual','e13':'reconstruction'}[branch]
                tokens=[w[key] for w in rows]
            else:
                rows=value['E14'][acoustic_branch if branch=='fused' else branch]['words']
                tokens=[tok for w in rows for tok in (w['alternatives'][0]['tokens']
                       if branch=='fused' and w['alternatives'] else [w['reconstruction']])]
            score.update(words=len(rows),withAcousticSupport=sum(w['support'] for w in rows))
            if ref is None:
                continue
            reference=ref.split()
            hit=lcs(reference,tokens)
            detail=dict(ordered=hit,reference=len(reference),output=len(tokens),
                        unmatched=len(tokens)-hit,whole=int(any(
                            tokens[i:i+len(reference)]==reference for i in range(len(tokens)))))
            details[name]=detail
            score.update(detail)
        summaries[branch]=dict(total=score,clips=details)
    summaries['diagnostics']=dict(
        splits={k:[dict(raw=w['word'],alternatives=w['alternatives']) for w in v['E14'][acoustic_branch]['words']
                   if w['alternatives']] for k,v in corpus.items()
                if any(w['alternatives'] for w in v['E14'][acoustic_branch]['words'])},
        skips={k:v['E14'][acoustic_branch]['possibleSkips'] for k,v in corpus.items()
               if v['E14'][acoustic_branch]['possibleSkips']})
    save(out/'lexical.json',corpus)
    save(out/'lexical-scores.json',summaries)
