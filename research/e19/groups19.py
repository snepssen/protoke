"""Coarticulation-aware group matching on shared, sample-indexed evidence."""
from bisect import bisect_left
from dataclasses import dataclass
import numpy as np
from lattice18 import group_alignment


@dataclass
class Evidence:
    t: np.ndarray
    x: np.ndarray
    p: np.ndarray
    coherence: np.ndarray
    curves: np.ndarray
    family: np.ndarray
    restart: np.ndarray
    level: np.ndarray | None = None
    backing: np.ndarray | None = None
    harmonic: np.ndarray | None = None

    def ix(self, sample):
        return min(len(self.t) - 1, int(self.t.searchsorted(sample)))

    def snapshot(self, sample, rate):
        i = self.ix(sample)
        n = max(1, round(.018 * rate / (self.t[1] - self.t[0])))
        lo, hi = max(0, i - n), min(len(self.t), i + n + 1)
        pre = self.x[lo:i + 1]
        post = self.x[i:hi]
        before = pre.mean(0)
        after = post.mean(0)
        near = self.x[lo:hi]
        mel_pre = before[40:60] - before[30]
        mel_post = after[40:60] - after[30]
        prev_hz = pre[pre[:, -3] > 0, -3]
        next_hz = post[post[:, -3] > 0, -3]
        step = None if not len(prev_hz) or not len(next_hz) else (
            float(12 * np.log2(np.median(next_hz) / np.median(prev_hz))))
        harmonic_change = None
        if self.harmonic is not None and len(prev_hz) and len(next_hz):
            harmonic_change = float(np.std(self.harmonic[lo:i + 1].mean(0)-self.harmonic[i:hi].mean(0)))
        pitch = float(self.x[i, -3] * 500)
        return dict(onset=float(self.curves[i, 0]), release=float(self.curves[i, 1]),
            voicing=float(self.x[i, -4]), hz=pitch if pitch > 0 else None,
            pitchStepSemitones=step, shortFlux=float(near[:, 4].max()), frication=float(self.p[lo:hi, 4].max()),
            highBandDeltaDb=float(after[8] - before[8]), localEnergyDb=float(near[:, 0].mean()),
            dipDb=float(min(pre[:, 0].max(), post[:, 0].max()) - near[:, 0].min()),
            levelChangeDb=float(after[0] - before[0]), voicingChange=float(after[-4] - before[-4]),
            shapeChangeDb=float(np.std(mel_post - mel_pre)), pitchRelativeEnvelopeChange=harmonic_change,
            coherence15=float(self.coherence[i, 1]), coherence50=float(self.coherence[i, 3]),
            restart=float(self.restart[lo:hi].max()),
            leadMinusBackingDb=None if self.level is None else float(self.level[i] - self.backing[i]))

    def endpoint(self, sample, rate, family, axis):
        obs = self.snapshot(sample, rate)
        edge = obs['onset' if axis == 0 else 'release']
        if family == 'noise':
            hint = .65 * obs['frication'] + .35 * min(1., abs(obs['highBandDeltaDb']) / 12)
        elif family == 'closure':
            hint = .55 * min(1., obs['dipDb'] / 18) + .45 * min(1., obs['shortFlux'] / 10)
        elif family in ('vowel', 'nasal'):
            hint = .40 * abs(obs['voicingChange']) + .40 * min(1., obs['shapeChangeDb'] / 14) + (
                    .20 * (1 - obs['coherence15']))
        else:
            hint = min(1., obs['dipDb'] / 16)
        # Pitch motion is metadata. It adds no attack or release evidence on its own.
        return .72 * edge + .28 * hint


def null_link(g, ambiguous=()):
    return dict(family=g[0], phones=g[1], occurrenceIds=[], start=None, end=None,
                startConfidence=None, endConfidence=None, unresolvedEvidence=list(ambiguous))


class Window:
    def __init__(self, candidates, rate, frames, evidence):
        self.items = sorted(candidates,key=lambda u:(u['start'],u['end'],u['id']))
        self.starts = [u['start'] for u in self.items]
        self.rate = rate
        self.frames = frames
        self.evidence = evidence
        self.by_id = {u['id']:u for u in self.items}
        self.endpoint_cache = {}

    def local(self, a, b):
        return self.items[bisect_left(self.starts,a):bisect_left(self.starts,b+1)]

    def edge(self, s, family, axis):
        key = (s,family,axis)
        if key not in self.endpoint_cache:
            self.endpoint_cache[key] = self.evidence.endpoint(s,self.rate,family,axis)
        return self.endpoint_cache[key]


def strict(groups, window, a, b):
    score, links = group_alignment(groups,window.local(a-.025*window.rate,b+.025*window.rate),
                                   a,b,window.rate)
    answers = []
    for q in links:
        g = q['family'], q['phones']
        ix = q['occurrenceId']
        if ix is None:
            answers.append(null_link(g))
        else:
            answers.append(dict(family=g[0],phones=g[1],occurrenceIds=[ix],start=q['start'],end=q['end'],
                startConfidence=window.edge(q['start'],g[0],0),endConfidence=window.edge(q['end'],g[0],1),
                unresolvedEvidence=[]))
    return score, answers


def group_options(groups, window, start, end, outer_limits=None, width_ms=100):
    sr = window.rate
    halo = width_ms * sr / 1000
    lo, hi = max(0,start-halo),min(window.frames,end+halo)
    if outer_limits:
        lo = max(lo,outer_limits[0])
        hi = min(hi,outer_limits[1])
    raw = [u for u in window.local(lo,hi) if u['end'] <= hi and u['end']-u['start']>=.022*sr]
    answers = []
    for i,g in enumerate(groups):
        family,phones = g
        expected = (i+.5) / len(groups)
        candidates = []
        atoms = [u for u in raw if u['sound']['probability'].get(family,0) >= .35]
        def include(a,b,ids,family_prob,quality,penalty=0):
            if b-a > (end-start+halo) or min(b,end+halo*.35) <= max(a,start-halo*.35):
                return
            left,right = [window.edge(s,family,j) for j,s in enumerate((a,b))]
            position = abs((a+b)/2 - (start+expected*max(end-start,1))) / max(.11*sr,end-start)
            excursion = (max(0,start-a)+max(0,b-end))/max(1,halo)
            utility = .80*family_prob+.20*quality+.17*(left+right)-.44
            utility -= .22*position+.11*excursion+penalty
            if utility <= -.18:
                return
            candidates.append(dict(family=family,phones=phones,occurrenceIds=ids,start=a,end=b,
                startConfidence=left,endConfidence=right,utility=utility,unresolvedEvidence=[]))
        for u in atoms:
            include(u['start'],u['end'],[u['id']],u['sound']['probability'][family],u['score'])
        # Join continuous pieces only when no strong renewal interrupts them.
        if family in ('vowel','nasal'):
            for u in atoms:
                others = [v for v in atoms if - .008*sr <= v['start']-u['end'] <= .017*sr
                          and v['end']>u['end']]
                others.sort(key=lambda v:abs(v['start']-u['end']))
                for v in others[:2]:
                    j = window.evidence.ix((v['start']+u['end'])/2)
                    if window.evidence.restart[j]>=.25 or window.evidence.coherence[j,1]<.56:
                        continue
                    include(u['start'],v['end'],[u['id'],v['id']],min(u['sound']['probability'][family],
                        v['sound']['probability'][family]), min(u['score'],v['score']),.10)
        candidates.sort(key=lambda p:(-p['utility'],p['start'],p['end'],p['occurrenceIds']))
        answers.append(candidates[:12])
    return answers


def compatible(first,second,rate):
    return not set(first['occurrenceIds']) & set(second['occurrenceIds']) and (
        first['end'] <= second['start'] + .012*rate and first['start'] < second['start'])


def anchor_for(options,start,end):
    ranked = []
    for i,candidates in enumerate(options):
        if not candidates or i==0 or i==len(options)-1:
            continue
        x = candidates[0]
        if x['start']<start or x['end']>end or x['utility']<.38 or min(
                x['startConfidence'],x['endConfidence'])<.49:
            continue
        alternative = next((p for p in candidates[1:] if set(p['occurrenceIds']).isdisjoint(x['occurrenceIds'])
                            and (p['start']>=x['end'] or p['end']<=x['start'])),None)
        if alternative and x['utility']-alternative['utility']<.14:
            continue
        ranked.append((x['utility'],i,x))
    return max(ranked,default=(None,None,None),key=lambda q:q[0])[1:]


def restrict(options, anchor, rate):
    at,span = anchor
    if span is None:
        return options
    return [[q for q in xs if (compatible(q,span,rate) if i<at else compatible(span,q,rate))]
            if i!=at else [span] for i,xs in enumerate(options)]


def directional(groups, options, rate, reverse=False):
    found = [null_link(g) for g in groups]
    last = None
    for i in (range(len(groups)-1,-1,-1) if reverse else range(len(groups))):
        for q in options[i]:
            works = last is None or (compatible(q,last,rate) if reverse else compatible(last,q,rate))
            if works and q['utility'] >= -.09:
                found[i] = q
                last = q
                break
    return found


def joint(groups, options, rate):
    # State stores the last observed span. A null group keeps that span unchanged.
    states = {(None,): (0., [], None)}
    for g, candidates in zip(groups,options):
        tails = {}
        for key,(total,path,last) in states.items():
            tails[key] = (total-.24, path+[null_link(g)], last)
        for q in candidates:
            valid = [item for item in states.values() if item[2] is None or compatible(item[2],q,rate)]
            if not valid:
                continue
            total,path,_ = max(valid,key=lambda item:item[0])
            key = tuple(q['occurrenceIds'])
            offer = total+q['utility']
            if key not in tails or offer>tails[key][0]:
                tails[key] = (offer,path+[q],q)
        states = tails
    score, links, _ = max(states.values(),key=lambda item:item[0])
    independent = {i for link in links for i in link['occurrenceIds']}
    for g,q,alternatives in zip(groups,links,options):
        if q['start'] is None:
            q['unresolvedEvidence'] = list(dict.fromkeys(i for p in alternatives[:3]
                                            for i in p['occurrenceIds'] if i in independent))
    return score,links


def analyse(groups, window, a, b, limits=None, width_ms=100):
    options = group_options(groups,window,a,b,limits,width_ms)
    anchor = anchor_for(options,a,b)
    options = restrict(options,anchor,window.rate)
    front = directional(groups,options,window.rate)
    back = directional(groups,options,window.rate,reverse=True)
    total,path = joint(groups,options,window.rate)
    agreed = []
    for g,f,h in zip(groups,front,back):
        agreed.append(f if f['occurrenceIds'] and f['occurrenceIds']==h['occurrenceIds'] else null_link(g))
    return dict(joint=path,forward=front,backward=back,agreement=agreed,score=total,anchorIndex=anchor[0])
