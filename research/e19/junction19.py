"""Joint previous-release and following-attack choices, with protected word times."""
from collections import Counter
import math
import numpy as np
from align18 import is_manual

MARGINS = (.00, .05, .12, .22, math.inf)


def relation(a, b, rate):
    gap = (b-a)*1000/rate
    if gap < -10:
        return 'overlap'
    if gap <= 10:
        return 'contact'
    if gap <= 50:
        return 'short-gap'
    return 'separation'


def sides(window, prior, positions, kind, axis, lock):
    found = [(prior,window.edge(prior,kind,axis))]
    if lock:
        return found
    limit = .110*window.rate
    options = [(int(s),window.edge(int(s),kind,axis)) for s in positions
               if 0<=s<window.frames and .012*window.rate<=abs(s-prior)<=limit]
    options.sort(key=lambda t:(-(t[1]-.46*abs(t[0]-prior)/limit),t[0]))
    for s,weight in options:
        if weight>=.34 and all(abs(s-v[0])>=.010*window.rate for v in found):
            found.append((s,weight))
        if len(found)==5:
            break
    return found


def association(u, prev, following, release, attack, rate, obs):
    a,b = u['start'],u['end']
    def contains(edge):
        return a-.020*rate<=edge<=b+.020*rate
    def affinity(k):
        return u['sound']['probability'].get(k,0.)
    left = (.47*affinity(prev)+.25*release[1]+.28*u['score']) if contains(release[0]) else 0
    right = (.47*affinity(following)+.25*attack[1]+.28*u['score']) if contains(attack[0]) else 0
    hypotheses = {'previous-release':left, 'following-attack':right,
        'shared-evidence':min(left,right)*(.6+.4*obs['coherence15']),
        'sustained-continuation':.75*obs['coherence50']*obs['voicing'] if a<=release[0]<attack[0]<=b else 0,
        'independent-repeat':.70*obs['restart']+.12*u['score'] if u.get('sources') and
                             any('restart' in s for s in u['sources']) else 0,
        'non-lexical-vocalisation':.23*obs['voicing']+.21*u['score'] if max(left,right)<.30 else 0,
        'instrument-or-stem-leakage':.45 if obs['leadMinusBackingDb'] is not None
           and obs['leadMinusBackingDb'] < -6 and obs['voicing']<.2 else 0,
        'delay-or-reverberation-tail':.38 if obs['levelChangeDb']<-5 and obs['restart']<.2 else 0,
        'unresolved':.42}
    order = sorted(hypotheses,key=lambda k:-hypotheses[k])
    best = order[0]
    # Close side scores mean both neighbours can refer to the same observations.
    if left>.52 and right>.52 and abs(left-right)<.12:
        best = 'shared-evidence'
    return dict(occurrenceId=u['id'],status=best,hypotheses=hypotheses)


def choose_pair(window, left, right, prev_kind, next_kind, release_positions, attack_positions,
                locked_left, locked_right):
    a0,e0 = left
    s0,b0 = right
    rate = window.rate
    e_opts = sides(window,e0,release_positions,prev_kind,1,locked_left)
    s_opts = sides(window,s0,attack_positions,next_kind,0,locked_right)
    if abs(s0-e0) > .40*rate:
        e_opts,s_opts = e_opts[:1],s_opts[:1]
    evaluated = []
    for end,ls in e_opts:
        for start,rs in s_opts:
            if (end,start)!=(e0,s0) and (end-a0<.042*rate or b0-start<.042*rate or
               start < a0 or end > b0):
                continue
            movement = (abs(end-e0)+abs(start-s0))/(.110*rate)
            gap_change = abs((start-end)-(s0-e0))/(.110*rate)
            old_rel, new_rel = relation(e0,s0,rate), relation(end,start,rate)
            unexpected = .10 if old_rel!=new_rel else 0.
            support = 0.
            if new_rel=='overlap':
                mid = window.evidence.snapshot((end+start)/2,rate)
                support = .12*min(ls,rs)*max(mid['voicing']*mid['frication'],
                                              mid['coherence15']*.65)
            if new_rel=='separation' and old_rel!='separation':
                mid = window.evidence.snapshot((end+start)/2,rate)
                support = .08*min(1.,mid['dipDb']/18)*(1-mid['voicing'])
            score = ls+rs-.45*movement-.24*gap_change-unexpected+support
            evaluated.append(dict(release=int(end),attack=int(start),releaseConfidence=ls,
                                  onsetConfidence=rs, score=score,
                                  relation=new_rel,signedGapSamples=int(start-end)))
    evaluated.sort(key=lambda x:(-x['score'], abs(x['release']-e0)+abs(x['attack']-s0)))
    selected = evaluated[0]
    original = next(v for v in evaluated if (v['release'],v['attack'])==(e0,s0))
    growth = selected['score']-original['score']
    area = window.local(min(e0,s0)-.12*rate,max(e0,s0)+.07*rate)
    area = sorted(area,key=lambda u: (abs((u['start']+u['end']-e0-s0)/2),-u['score']))[:6]
    owners = [association(u,prev_kind,next_kind,(selected['release'],selected['releaseConfidence']),
                          (selected['attack'],selected['onsetConfidence']),rate,
                          window.evidence.snapshot((u['start']+u['end'])/2,rate)) for u in area]
    return dict(prior=original,proposal=selected,margin=growth,alternatives=evaluated[:4],
                leftFamily=prev_kind,rightFamily=next_kind,ownership=owners)


def apply_pairs(bounds, pairs, rate, threshold):
    output = bounds.copy()
    if math.isinf(threshold):
        return output
    for i,edge in sorted(enumerate(pairs),key=lambda q:-q[1]['margin']):
        if edge['margin']<threshold:
            continue
        proposed = edge['proposal']
        a,b = proposed['release'],proposed['attack']
        if (a,b) == (bounds[i,1],bounds[i+1,0]):
            continue
        if a-output[i,0]<.042*rate or output[i+1,1]-b<.042*rate:
            continue
        output[i,1],output[i+1,0] = a,b
    return output


def word_locks(alignment):
    return [is_manual(w) or p['fixed'] for w,p in zip(alignment['rawNative'],alignment['pronunciations'])]


def relation_report(bounds, predictions, row, rate, offset):
    links = dict(row['links'])
    states = ('overlap','contact','short-gap','separation')
    matrix = {key:Counter({name:0 for name in states}) for key in states}
    for i in range(len(bounds)-1):
        if i not in links or i+1 not in links or links[i+1]!=links[i]+1:
            continue
        l,r = (row['official'][links[j]] for j in (i,i+1))
        true = relation(round(l['end']*rate)-offset,round(r['start']*rate)-offset,rate)
        got = relation(predictions[i,1],predictions[i+1,0],rate)
        matrix[true][got] += 1
    return matrix
