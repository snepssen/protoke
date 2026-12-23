"""Exploratory candidate lattice, joint pitch/attack evidence and reconstruction."""
from collections import Counter, defaultdict
from itertools import product
import numpy as np
from sound_inputs import W, ORIGINAL, read, save, digest, require
from sound_learn import link, motion, anchor
from sound_decode import words, sim
from sound_score import assign, valid, lcs


def reserve(main, extra, sr):
    return [sorted(a+[p for p in b if all(abs(p-q)>.030*sr for q in a)])
            for a,b in zip(main,extra)]


def axes(m):
    shift = m.get('semitones')
    return dict(pitchChange=None if shift is None else abs(shift)>1,
                resetCue=None if m['kind']=='unknown' else m['kind']=='renewal',
                interruption=m.get('dipDb',0)>=16)


def factorial():
    from continuity import direct, Model, measure
    model = Model()
    result = []
    for sr,f0,step,gap in product((44100,48000),(155,235,320),(-4,0,4),(False,True)):
        sec = np.arange(sr)/sr-.5
        freq = f0*2**(step*np.clip((sec+.012)/.024,0,1)/12)
        phase = np.cumsum(2*np.pi*freq/sr)
        y = .2*sum(np.sin(phase*h)/h for h in range(1,9))
        if gap:
            y *= np.clip((abs(sec)-.006)/.009,0,1)
        t,x,_ = measure(y.astype('f'),sr)
        p = direct(x)
        m = motion(dict(t=t,x=x,p=p,z=model(x,p),sr=sr),sr//2)
        result.append(dict(rate=sr,f0=f0,step=step,gap=gap,**m,**axes(m)))
    return result


def lattice(row):
    e,sr = row['edges'],row['sr']
    grid = dict(e,reserve=reserve(e['learned'],e['spectral'],sr))
    return {k:dict(starts=on,ends=off,candidates=list(link([on,off],sr)))
            for k,(on,off) in grid.items()}


def extension(row, sheet):
    base = row['reconstruction']
    i = row['position']
    ids = row['occurrenceIds']
    if i is None or len(ids)<2 or row['possibleFragment'] or row['possibleRepeat']:
        return [base]
    raw = row['word']
    choices = [(sim(raw,''.join(sheet[j:j+n])),sheet[j:j+n])
               for n in (2,3) if n<=len(ids)
               for j in range(max(0,i-n+1),min(i+1,len(sheet)-n+1))]
    if not choices:
        return [base]
    score,candidate = max(choices)
    if score>=.82 and score>=sim(raw,sheet[i])+.12:
        return candidate
    return [base]


def build(acoustic, lang):
    out = {}
    for name,row in acoustic.items():
        sheet = words(' '.join(read(W/(row['song']+'.json'))))
        units = row['units']
        for u in units:
            u['evidence'] = axes(u['motion'])
            u['identity'] = 'unassigned'
            u['durationState'] = ('unresolved' if u['end'] is None else
                                  'long' if u['extended'] else 'measured')
            u['occurrence'] = f"{name}.{u['id']}"
        passage = lang[name]
        for w in passage['words']:
            w['alternative'] = extension(w,sheet)
        # Keep the primary skip path distinct from an alternative fused-word reading.
        covered = set()
        for w in passage['words']:
            if len(w['alternative'])>1:
                i,n = w['position'],len(w['alternative'])
                positions = [j for j in range(max(0,i-n+1),i+1) if sheet[j:j+n]==w['alternative']]
                if len(positions)==1:
                    covered.update(range(positions[0],positions[0]+n))
        passage['alternativeSkips'] = [s for s in passage['possibleSkips'] if s['position'] not in covered]
        out[name] = dict(rate=row['sr'],lane=row['lane'],source='unknown',outside='unknown',
                         occurrences=units,streams=lattice(row),passage=passage)
    return out


def evaluate(out):
    # All references remain on this side of the pipeline.
    refs = {r['clip']:r for r in read(ORIGINAL/'master.json')}
    ref_layer, hits, repeated = {}, defaultdict(Counter), Counter()
    for name,r in out.items():
        row = refs[name]
        events = row['events']
        sr = r['rate']
        ref_layer[name] = dict(row, outside='unknown',events=[dict(
            e,occurrence=f"{name}.ref.{e['id']}",literalParts=e['label'].split('/'),
            cue=anchor(e['label']),boundaryStatus='uncertain' if e['uncertain'] else 'reviewed')
            for e in events])
        labels = [[e['start'],e['end']] for e in events
                  if valid(e,sr,'start') and valid(e,sr,'end')]
        for method,stream in r['streams'].items():
            spans = [[u['start'],u['end']] for u in stream['candidates'] if u['end'] is not None]
            links = assign(spans,labels,.03*sr)
            hits[method].update(eligible=len(labels),proposed=len(spans),hit=len(links))
        group = ('pitch' if name in ('T01','T08') else 'renewal' if name in ('T05','T25','T43') else None)
        if not group:
            continue
        idx = [j for j,e in enumerate(events) if valid(e,sr,'start')]
        links = assign([u['start'] for u in r['occurrences']],[events[i]['start'] for i in idx],.03*sr)
        for k,i in enumerate(idx):
            if not i or events[i]['label']!=events[i-1]['label']:
                continue
            repeated[group+'Count']+=1
            if k in links:
                u = r['occurrences'][links[k]]
                repeated[group+'Found']+=1
                for field,val in u['evidence'].items():
                    repeated[group+field+str(val)]+=1
    save(W/'reference-layer.json',ref_layer)
    checks = Counter()
    fixtures = factorial()
    save(W/'factorial.json',fixtures)
    for row in fixtures:
        key = ('gap' if row['gap'] else 'steadyLevel')+('Move' if row['step'] else 'Fixed')
        checks[key+'Count']+=1
        for field in ('pitchChange','interruption','resetCue'):
            checks[key+field+str(row[field])]+=1
    totals = defaultdict(Counter)
    changes = {}
    for name,text in read(W/'phrases.json').items():
        seq = out[name]['passage']['words']
        for branch in ('extended','linkedOnly'):
            p = [a for w in seq if branch=='extended' or w['support'] for a in w['alternative']]
            a = text.split()
            totals[branch].update(ordered=lcs(a,p),output=len(p),reference=len(a),
                                  whole=int(any(p[i:i+len(a)]==a for i in range(len(p)))))
        for w in seq:
            if len(w['alternative'])>1:
                changes.setdefault(name,[]).append([w['word'],w['alternative']])
    return dict(completeSpans=hits,repeated=repeated,controls=checks,passages=totals,changes=changes)


if __name__=='__main__':
    for line in (W/'primary.sha256').read_text().splitlines():
        h,f = line.split(maxsplit=1)
        require(digest(W/f)==h,f)
    out = build(read(W/'acoustic.json'),read(W/'language.json'))
    save(W/'candidate-layer.json',out)
    result = evaluate(out)
    save(W/'secondary.json',result)
    print(result)
