"""Success and failure plots using registered clocks and known references."""
from pathlib import Path
import sys
import numpy as np
from audit20 import window_for
from controls import measured
from figures21 import mark
from native22 import synthetic
from preview19 import BLUE, GREY, PLUM, RUST, TEAL, graph
from sound_inputs import R, read, save


def intervals(g,origin):
    return [(e['associatedSupport'][0]-origin,e['associatedSupport'][1]-origin,e['expectedFamily'])
            for e in g if e['associatedSupport'] is not None]


def main(out):
    figures=out/'figures'
    figures.mkdir(exist_ok=True)
    baseline=read(R/'runs/e20/adaptive.json')['clips']
    fusion=read(out/'fusion.json')['clips']
    choices=read(out/'song-diagnostics.json')['conflict']
    display=read(out/'orthography.json')['clips']
    timing=read(out/'timing.json')
    audit=read(out/'regression-audit.json')
    rendered={}

    def word_plot(name,k,i,title,caption,lanes):
        _,w=window_for(k)
        diag=w.evidence
        origin=fusion[k]['excerptOriginSample']
        word=fusion[k]['words'][i]
        p=word['publishedWord']
        a,b=p['startSample']-origin,p['endSample']-origin
        graph(figures/(name+'.png'),title,caption,diag.t,diag.x,w.rate,(a-.15*w.rate,b+.15*w.rate),
              [('Published word',BLUE,[(a,b,word['text'])]),*lanes(origin,w.rate)],diag.coherence[:,3],
              diag.restart,origin)

    def e20cuts(k,i):
        return [v['sample'] for v in baseline[k]['words'][i]['landmarks'] if v['accepted']]

    def e22cuts(k,i):
        return [v['sample'] for v in fusion[k]['words'][i]['landmarks']]

    for k,data in choices.items():
        for change in data['changes']:
            i=change['word']
            old=e20cuts(k,i)
            text=display[k]['words'][i]
            segments=text['presentation']['mixed']
            if old and len(segments)>2 and any(p['startSample']==change['edge']['sample'] for p in segments):
                rendered=dict(clip=k,word=i)
                break
        if rendered:
            break
    assert rendered
    k,i=rendered['clip'],rendered['word']
    word=display[k]['words'][i]
    split=word['presentation']['mixed']
    chars=word['orthographic']['graphemes']
    text=lambda a,b:''.join(x['text'] for x in chars[a:b])
    def with_text(origin,rate):
        return [('E20 landmarks',GREY,mark([s-origin for s in e20cuts(k,i)],rate)),
                ('E22 landmarks',TEAL,mark([s-origin for s in e22cuts(k,i)],rate)),
                ('Spelling fragments',PLUM,[(p['startSample']-origin,p['endSample']-origin,
                    text(*p['graphemeRange'])) for p in split])]
    word_plot('highlighting',k,i,f"{fusion[k]['recording']} · {word['text']}",
              'The word retains its outer clock. The shaded groups use observed internal transitions.',
              with_text)
    word_plot('supplement',k,i,f"One new observation supplements {word['text']}",
              'The compatible endpoint remains attached while the previous landmarks survive.',
              with_text)

    def clocked(origin,rate):
        old=audit['clocked']['E20']
        trial=audit['clocked']['E21Combined']
        revised=audit['clocked']['E22']
        held=intervals(old['phoneticPath']['groups'],origin)
        moved=intervals(trial['phoneticPath']['groups'],origin)
        return [('E20 support',GREY,held),('E21 support',PLUM,moved),
                ('E20 landmarks',GREY,mark([s-origin for s in e20cuts('07',14)],rate)),
                ('E22 landmarks',TEAL,mark([e['sample']-origin for e in revised['landmarks']],rate))]
    word_plot('clocked','07',14,'Single File · Clocked',
        'Both vowel edges survive. E22 keeps the closure onset as a separate acoustic hypothesis.',clocked)
    word_plot('cluster','07',14,'An unresolved consonant cluster',
        'The expected /kl/ and /kt/ each contain unresolved articulation information.',
        lambda o,r:[('E20 support',GREY,intervals(audit['clocked']['E20']['phoneticPath']['groups'],o)),
                    ('E22 landmarks',TEAL,mark([s-o for s in e22cuts('07',14)],r))])

    issue=next((k,q) for k,v in choices.items() for q in v['rejections']
               if q['edge'].get('proposal')=='E21-qualified' and q['reason']=='incompatible-observed-interval')
    k,q=issue
    i=q['word']
    word_plot('failure',k,i,'A supported candidate conflicts with a protected interval',
        'The candidate in amber cannot be attached without changing the existing articulation support.',
        lambda o,r:[('E20 retained',TEAL,mark([s-o for s in e20cuts(k,i)],r)),
                    ('Withheld proposal',RUST,mark([q['edge']['sample']-o],r))])

    release=next(q for q in timing['rows'] if q['condition']=='predicted' and q['E20Protected'][1] is None
                 and q['releaseOnly'][1] is not None)
    a,b=release['reference']
    rate=release['rate']
    with np.load(R/'runs/e19/nus'/f"{release['fixture']}.npz") as raw:
        graph(figures/'release.png','Recovered nasal release in “my”',
              'Independent NUS phone label and an observed terminal edge 9.1 ms apart.',
              raw['t'],raw['x'],rate,(a-.075*rate,b+.10*rate),[
                  ('Phone reference',BLUE,[(a,b,'nasal')]),
                  ('Reference release',GREY,mark([b],rate)),
                  ('E22 nasal release',TEAL,mark([release['releaseOnly'][1]],rate))],
              raw['coherence'][:,3],raw['restart'])

    w,_,_=synthetic()
    rate=w.rate
    t=np.arange(rate)/rate
    q=np.where(t<.5,.24*np.sin(2*np.pi*180*t),0.)
    acoustic=measured(q.astype('f'),rate)
    graph(figures/'contradiction.png','A true stop contradicts the automatic baseline',
          'Controlled fixture. The conflict policy corrects the release; a manually locked version retains the old sample.',
          acoustic['t'],acoustic['x'],rate,(rate*.33,rate*.58),[
              ('Incorrect E20 fixture',RUST,mark([20040],rate)),
              ('Known stop and E22',TEAL,mark([24000],rate))])

    c=read(R/'runs/e21/continuity.json')
    s=c['passages']['slow']
    rate=48000
    with np.load(R/'runs/e10/slow.npz') as raw,np.load(R/'runs/e21/traces/slow.npz') as trace:
        graph(figures/'sustain.png','Verdict Garbage · sustained vowel',
              'Pitch movements and acoustic renewal hypotheses live on separate lanes.',
              raw['t'],raw['x'],rate,(2*rate,8*rate),[
                  ('Pitch changes',BLUE,mark(s['pitch'],rate)),('Original renewal cues',GREY,mark(s['frozen'],rate)),
                  ('Qualified E21 cues',TEAL,mark(s['qualified'],rate))],trace['continuity'],trace['renewal'],207*rate)
    s=c['acousticRepertoire']['no']
    _,v=window_for('03')
    rate=v.rate
    origin=fusion['03']['excerptOriginSample']
    graph(figures/'repeat.png','Now or Later · consecutive No fragments',
          'Three reviewed words and distinct acoustic support. Renewals remain independent of text.',
          v.evidence.t,v.evidence.x,rate,(s['span'][0]-origin,s['span'][1]-origin),[
              ('Reviewed words',BLUE,[(a-origin,b-origin,'No') for a,b in s['reference']]),
              ('Independent selections',TEAL,[(a-origin,b-origin,'') for a,b in s['selected']])],
          v.evidence.coherence[:,3],v.evidence.restart,origin)
    save(out/'figures.json',dict(songSupplement=rendered,blockedExample=dict(clip=issue[0],word=issue[1]['word']),
                                 releaseExample=release))


if __name__=='__main__':
    main(Path(sys.argv[1]))
