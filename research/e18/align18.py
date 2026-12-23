"""Forward/backward lattice alignment with independent acoustic spans and null links."""
from bisect import bisect_left
from difflib import SequenceMatcher
from pathlib import Path
import sys
import time
import numpy as np
from lattice18 import group_alignment, routes, token
from sound_decode import words
from sound_inputs import R, read, save

NATIVE = R / 'runs/e8/native'


def supplied_links(native, sheet):
    # Sequence blocks locate a lyric passage. Disagreements remain alternatives.
    observed = [token(w['text']) for w in native]
    mapping = {}
    matcher = SequenceMatcher(None, observed, sheet, autojunk=False)
    inserts = []
    for tag,i,j,a,b in matcher.get_opcodes():
        if tag == 'equal':
            mapping.update({i+k: (a+k, sheet[a+k], True) for k in range(j-i)})
        elif tag == 'replace' and j-i == b-a and 0 < j-i <= 3:
            mapping.update({i+k: (a+k, sheet[a+k], False) for k in range(j-i)})
        elif tag == 'insert' and 0<i<len(native) and b-a <= 3:
            inserts.append(dict(before=i, sheetIds=list(range(a,b)), words=sheet[a:b]))
    return mapping, inserts


def is_manual(w):
    return w.get('manual') or w.get('status') in {
        'manuallyVerified', 'manuallyLocked', 'deliberatelyUntimed'}


class AcousticWindow:
    def __init__(self, value, features):
        self.rate = value['rate']
        self.offset = value['masterOffset']
        self.limit = value['frames']
        self.candidates = sorted(value['candidates'], key=lambda u:(u['start'],u['end']))
        self.starts = [u['start'] for u in self.candidates]
        self.endpoints = [sorted({u[key] for u in self.candidates} | set(value[open_key]))
                          for key, open_key in [('start','openStarts'),('end','openReleases')]]
        self.t = features['samples']
        self.s = features['curves']
        self.coherence = features['coherence']

    def confidence(self, points, axis):
        return self.s[np.searchsorted(self.t, points).clip(0,len(self.t)-1),axis]

    def nearby(self, a, b):
        i = bisect_left(self.starts,a)
        j = bisect_left(self.starts,b)
        return self.candidates[i:j]

    def positions(self, prior, axis):
        reach = .19*self.rate
        edges = self.endpoints[axis]
        lo,hi = bisect_left(edges,prior-reach),bisect_left(edges,prior+reach+1)
        options = [q for q in edges[lo:hi] if 0<=q<=self.limit and abs(q-prior) >= .012*self.rate]
        confidence = self.confidence(options,axis)
        merit = confidence-.29*abs(np.asarray(options)-prior)/reach
        order = sorted(range(len(options)),key=lambda i:(-merit[i], options[i]))
        picks = []
        for i in order:
            q = options[i]
            if confidence[i] >= .32 and all(abs(q-other)>=.018*self.rate for other in picks):
                picks.append(q)
            if len(picks) == 3:
                break
        return [prior]+picks

    def anchor(self, a, b, reliable_text):
        if not reliable_text or a<0 or b>self.limit:
            return False
        physical = [max([float(self.confidence(q,i)) for q in edges[
                        bisect_left(edges,p-.020*self.rate):bisect_left(edges,p+.020*self.rate)]]+[0])
                    for i,(p,edges) in enumerate(zip((a,b),self.endpoints))]
        return min(physical)>=.69


def create_options(w, lyric, e):
    rate = e.rate
    a,b = [round(w[key]*rate)-e.offset for key in ('start','end')]
    raw = w['text']
    pronunciation = routes(raw, lyric[1] if lyric else None)
    fixed = is_manual(w) or e.anchor(a,b,bool(lyric and lyric[2])) or a<0 or b>e.limit
    possible = [(a,b)] if fixed else [
        (u,v) for u in e.positions(a,0) for v in e.positions(b,1)
        if v-u >= .042*rate and (v-u) <= max(.44*rate,1.8*(b-a))]
    if (a,b) not in possible:
        possible.insert(0,(a,b))
    neighbours = e.nearby(a-.22*rate,b+.22*rate)
    values = []
    for u,v in possible:
        physical = float(e.confidence(u,0)+e.confidence(v,1))
        costs = .45*(abs(u-a)+abs(v-b))/(.19*rate)
        costs += .20*abs((v-u)-(b-a))/(.19*rate)
        base_score = physical-costs
        route_results = []
        for path in pronunciation:
            if path['kind']=='omission':
                continue
            score, links = group_alignment(path['groups'], neighbours, u, v, rate)
            normalised = score / max(1,len(path['groups']))
            usable = sum(link['occurrenceId'] is not None for link in links)
            extra_groups = max(0,len(path['groups'])-len(pronunciation[0]['groups']))
            if path['kind'] in {'repeat','stutter'} and (usable < 2 or usable <= extra_groups):
                continue
            route_results.append((normalised-path['penalty'],path,links))
        if route_results:
            score, chosen, links = max(route_results,key=lambda v:v[0])
        else:
            score, chosen, links = 0., pronunciation[-1], []
        values.append(dict(start=u,end=v,acoustic=base_score,pronunciation=base_score+.72*score,
                           route=chosen['kind'], reading=chosen['text'], groups=links,
                           prior=(u,v)==(a,b)))
    values.sort(key=lambda v:not v['prior'])
    assert values[0]['prior']
    support = max([v['acoustic'] for v in values]+[0])
    # A missing performance is a lexical hypothesis. It cannot delete independent evidence.
    omission = dict(start=None,end=None,route='omission',independentSupport=support,
                    preferred=support < .40 and not fixed)
    return dict(raw=raw, supplied=lyric, options=values, fixed=bool(fixed),
                lattice=pronunciation, omission=omission)


def transitions(left, right, rate):
    a0,b0 = left[0]['start'],left[0]['end']
    c0,d0 = right[0]['start'],right[0]['end']
    a = np.array([q['start'] for q in left])[:,None]
    b = np.array([q['end'] for q in left])[:,None]
    c = np.array([q['start'] for q in right])[None,:]
    d = np.array([q['end'] for q in right])[None,:]
    overlap = np.maximum(0,b-c)
    allowed_overlap = max(0,b0-c0)+.025*rate
    score = -.8*np.maximum(0,overlap-allowed_overlap)/(.1*rate)
    score -= .25*np.abs((c-b)-(c0-b0)) / (.19*rate)
    valid = (c-a>=min(c0-a0,0)) & (d-b>=min(d0-b0,0))
    score[~valid] -= 4
    return score


def decode(sequence, mode, rate, allow_omissions=False):
    """Bidirectional max-product alignment and per-slot change margin."""
    choices = []
    for q in sequence:
        options = list(q['options'])
        if allow_omissions and q['omission']['preferred']:
            prior = options[0]
            options.append(dict(start=prior['start'],end=prior['end'],route='omission',
                 reading=q['raw'],groups=[],prior=False,omitted=True,pronunciation=.38,acoustic=.38))
        choices.append(options)
    scores = [np.array([q[mode] for q in row]) for row in choices]
    links = [transitions(a,b,rate) for a,b in zip(choices,choices[1:])]
    forward = [scores[0]]
    backpointers = []
    for i,edge in enumerate(links,1):
        m = forward[-1][:,None]+edge
        forward.append(scores[i]+m.max(0))
        backpointers.append(m.argmax(0))
    backward = [np.zeros(len(choices[-1]))]
    for i in range(len(links)-1,-1,-1):
        backward.append((links[i]+scores[i+1]+backward[-1]).max(1))
    backward = backward[::-1]
    pick = [int(forward[-1].argmax())]
    for m in backpointers[::-1]:
        pick.append(int(m[pick[-1]]))
    result = []
    for i,j in enumerate(pick[::-1]):
        total = forward[i]+backward[i]
        value = choices[i][j]
        assert total.max()-total[j]<1e-8
        result.append(dict(**value,margin=float(total[j]-total[0])))
    return result


def sheet_extras(inserts, sequence, decoded, e):
    output = []
    for prior in inserts:
        i = prior['before']
        if not sequence[i-1]['fixed'] or not sequence[i]['fixed']:
            continue
        a,b = decoded[i-1]['end'],decoded[i]['start']
        if not .03*e.rate <= b-a <= 1.0*e.rate:
            continue
        relevant = e.nearby(a,b)
        hypotheses = []
        for w in prior['words']:
            path = routes(w)[0]
            score, links = group_alignment(path['groups'], relevant, a,b,e.rate)
            candidates = [u for u in links if u['occurrenceId'] is not None]
            hypotheses.append(dict(text=w, kind='possible-missed-or-omitted', groups=links,
                          acousticSupport=score, plausible=bool(candidates and score>0)))
        output.append(dict(**prior, start=a,end=b,hypotheses=hypotheses))
    return output


def main(out):
    start = time.perf_counter()
    native = read(NATIVE / 'native_word_timeline.json')
    for key, words_native in native.items():
        acoustic = read(out / f'{key}.acoustic.json')
        with np.load(out/f'{key}.evidence.npz') as data:
            e = AcousticWindow(acoustic,data)
        sheet = words((NATIVE/f'{key}-lyrics.txt').read_text())
        mapping,inserts = supplied_links(words_native,sheet)
        lattice = [create_options(w,mapping.get(i),e) for i,w in enumerate(words_native)]
        by_mode = {name:decode(lattice,name,e.rate) for name in ('acoustic','pronunciation')}
        optional = decode(lattice,'pronunciation',e.rate,allow_omissions=True)
        for i,u in enumerate(optional):
            if u.get('omitted'):
                optional[i] = dict(u, priorWindow=[u['start'],u['end']],start=None,end=None)
        used = {u['occurrenceId'] for w in by_mode['pronunciation'] for u in w['groups']
                if u['occurrenceId'] is not None}
        result = dict(rate=e.rate,masterOffset=e.offset,rawNative=words_native,
                      modes=by_mode,optionalReading=optional,pronunciations=[dict(fixed=x['fixed'],supplied=x['supplied'],
                      lattice=x['lattice'],omission=x['omission']) for x in lattice],
                      unassigned=[u['id'] for u in acoustic['candidates'] if u['id'] not in used],
                      missingWordAlternatives=sheet_extras(inserts,lattice,by_mode['pronunciation'],e))
        save(out/f'{key}.alignment.json',result)
        print(key, len(lattice), sum(x['fixed'] for x in lattice), len(result['unassigned']), flush=True)
    save(out/'alignment-cost.json',dict(seconds=time.perf_counter()-start))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
