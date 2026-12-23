"""Reproducible plots of confusion, recurrence, continuity and decoder failures."""
from pathlib import Path
import sys
import numpy as np
from audit20 import window_for
from controls import measured
from preview19 import BLUE, DARK, GREY, PLUM, RUST, TEAL, graph
from samples import fixtures
from sound_inputs import R, read
from states import load_rows

E16=R/'runs/e16'
E20=R/'runs/e20'


def mark(samples,rate):
    width=round(.0035*rate)
    return [(s-width,s+width,'') for s in samples]


def sound_case(out,rows,name,title,item,caption,extra=()):
    row=rows[item['clip']]
    a,b=item['bounds']
    rate=row['sr']
    nearby=[(q['start'],q['end'],q['label']) for q in row['events']
            if q['id']!=item['id'] and not q['uncertain']]
    lanes=[('Reviewed perception',TEAL,[(a,b,item['literal'])]),
           ('Adjacent annotations',GREY,nearby),*extra]
    compared=[(u,v) for _,_,spans in extra for u,v,_ in spans]
    low=min([a]+[u for u,_ in compared])
    high=max([b]+[v for _,v in compared])
    with np.load(E16/f"{item['clip']}.npz") as base:
        graph(out/f'{name}.png',title,caption,row['t'],row['x'],rate,
              (max(0,low-.12*rate),min(row['t'][-1],high+.15*rate)),lanes,
              base['coherence'][:,3],base['state'],row['offset'])


def main(out):
    figures=out/'figures'
    figures.mkdir(exist_ok=True)
    corpus=load_rows()
    identities=read(out/'identity.json')['comparisons']
    def select(case,family,win,lose):
        return next(v for v in identities[case]['items'] if v['family']==family
                   and v['predictions'][win]==family and v['predictions'][lose]!=family)
    nasal=select('nasal-vowel','nasal','isolated','E16')
    closure=select('closure-noise','closure','isolated','context')
    for item,name,title in [(nasal,'nasal-vowel','Nasal inside strong voicing'),
                            (closure,'closure-noise','Closure competing with release noise')]:
        p=item['predictions']
        caption=f"{item['clip']} · E16 {p['E16']} · isolated {p['isolated']} · context {p['context']}"
        sound_case(figures,corpus,name,title,item,caption)
    rows=read(out/'adaptation.json')['items']
    failure=next(u for u in rows if u['clip']=='T44' and
        u['family']==u['predictions']['general']!=u['predictions']['generalPlusPerformer'])
    exemplar=failure['profiles']['sameSong']['nearest']
    assert exemplar['clip']==failure['clip']
    sound_case(figures,corpus,'adaptation-failure','A plausible exemplar reinforces the wrong answer',
        failure,'T44 · vowel in the general model · pooled profile changes it to noise · register profile retains vowel',
        [('Closest exemplar',RUST,[(*exemplar['bounds'],'noise')])])

    continuity=read(out/'continuity.json')
    sustain=continuity['passages']['slow']
    rate=48000
    with np.load(R/'runs/e10/slow.npz') as raw,np.load(out/'traces/slow.npz') as traces:
        graph(figures/'sustained.png','Verdict Garbage · expressive sustained vowel',
              'Pitch movements and candidate renewals are visible on separate lanes.',
              raw['t'],raw['x'],rate,(2*rate,8*rate),[
                  ('Tracked movements',BLUE,mark(sustain['pitch'],rate)),
                  ('E17 candidates',GREY,mark(sustain['frozen'],rate)),
                  ('E21 qualified cues',RUST,mark(sustain['qualified'],rate))],
              traces['continuity'],traces['renewal'],sustain['start']*rate)

    chosen=next(q for q in continuity['similarity']['comparisons']
                if q['fixture']=='clocked-0-dry' and q['id']==1)
    fixture=next(f for f in fixtures('test') if f.name==chosen['fixture'])
    known=read(R/'runs/e17/controls.json')['fixtures'][fixture.name]
    rate=fixture.sr
    track=measured(fixture.x,rate)
    prototype,repeat,other=chosen['samples']
    selected=[(a,b,label) for a,b,label in fixture.events]
    graph(figures/'renewal.png','Genuine renewals in a controlled digital edit',
          'The known repeated source slices have distinct onsets, including directly adjacent repeats.',
          track['t'],track['x'],rate,(0,min(len(fixture.x),round(.23*rate))),[
              ('Digital edit truth',TEAL,selected),('E17 candidate onsets',GREY,mark(known['adaptive'],rate))],
          restart=track['p'][:,0])
    graph(figures/'recurrence.png','Same-source acoustic identity across separate onsets',
          f"Phase-distance to the audio prototype is {chosen['same'][1]:.2f} for the repeat and "
          f"{chosen['other'][1]:.2f} for the alternative.",
          track['t'],track['x'],rate,(0,min(len(fixture.x),round(.20*rate))),[
              ('Prototype',BLUE,[(*prototype,'source')]),('Recurring query',TEAL,[(*repeat,'repeat')]),
              ('Other fragment',PLUM,[(*other,'other')])],restart=track['p'][:,0])

    row=read(out/'decoder-songs.json')['denseExample']['combined']
    _,window=window_for('07')
    ev=window.evidence
    origin,rate=row['origin'],row['rate']
    word=row['E20']['publishedWord']
    a,b=word['startSample']-origin,word['endSample']-origin
    def support(w):
        return [(g['associatedSupport'][0]-origin,g['associatedSupport'][1]-origin,g['expectedFamily'])
                for g in w['phoneticPath']['groups'] if g['associatedSupport'] is not None]
    def cuts(w):
        return mark([g['sample']-origin for g in w['landmarks'] if g['accepted']],rate)
    graph(figures/'dense-word.png','Single File · Clocked under acoustic competition',
          'Fixed word clock and independent evidence. These paths lack independently labelled internal phones.',
          ev.t,ev.x,rate,(a-.15*rate,b+.15*rate),[
              ('Published word',BLUE,[(a,b,'Clocked')]),('E20 support',GREY,support(row['E20'])),
              ('E21 support',PLUM,support(row['E21'])),('E20 accepted cuts',TEAL,cuts(row['E20'])),
              ('E21 accepted cuts',RUST,cuts(row['E21']))],ev.coherence[:,3],ev.restart,origin)


if __name__=='__main__':
    main(Path(sys.argv[1]))
