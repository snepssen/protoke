"""Spectral microscope plots on the original evidence grids."""
from html import escape
from pathlib import Path
import sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
from sound_inputs import R, read, save

E18 = R/'runs/e18'
DARK = '#17243a'
BLUE = '#236895'
TEAL = '#007565'
RUST = '#a6471c'
PLUM = '#754983'
GREY = '#617488'


def graph(path, title, caption, t, x, rate, bounds, lanes, coherence=None, restart=None, origin=0):
    a,b = bounds
    width,height,left,right = 1500,590+31*len(lanes),195,1460
    img = Image.new('RGB',(width,height),'#fbfcfe')
    draw = ImageDraw.Draw(img)
    fonts = {}
    def text(xx,yy,s,sz=17,col=DARK,bold=False,anchor='lm'):
        key = sz,bold
        if key not in fonts:
            font = 'Arial Bold' if bold else 'Arial'
            fonts[key] = ImageFont.truetype(f'/System/Library/Fonts/Supplemental/{font}.ttf',sz)
        draw.text((xx,yy),s,font=fonts[key],fill=col,anchor=anchor)
    def screen(s):
        return left+round((max(a,min(b,s))-a)*(right-left)/max(1,b-a))
    text(32,34,title,29,bold=True)
    text(32,70,caption,18)
    keep = (t>=a)&(t<b)
    if not np.any(keep):
        raise ValueError(f'No observations for {path.name}')
    colour = np.array([[13,22,44],[45,62,107],[55,129,161],[40,177,170],[244,212,131],[255,245,210]])
    # Same 22 ms mel waterfall convention as E16 Figures.
    mel = np.clip((x[keep,40:60].T[::-1]+70)/64,0,1)
    rgb = np.stack([np.interp(mel,np.linspace(0,1,6),c) for c in colour.T],axis=-1)
    img.paste(Image.fromarray(rgb.astype('uint8')).resize((right-left,210),Image.Resampling.NEAREST),
              (left,103))
    text(32,179,'20 mel bands',17,bold=True)
    text(32,205,'22 ms window',16)
    text(32,231,'Low frequencies at base',14)
    grid = t[keep]
    def trace(values, y, h, color, mask=None):
        segment = []
        mask = np.ones(len(values),dtype=bool) if mask is None else mask
        for tt,value,valid in zip(grid,values,mask):
            if valid:
                segment.append((screen(tt),y+h-round(h*np.clip(value,0,1))))
            else:
                if len(segment)>1:
                    draw.line(segment,fill=color,width=3)
                segment = []
        if len(segment)>1:
            draw.line(segment,fill=color,width=3)
    for y,h in ((328,72),(414,74)):
        draw.rectangle((left,y,right,y+h),fill='#e8eef5')
        draw.line((left,y+h//2,right,y+h//2),fill='#cbd7e3')
    text(32,347,'Coherence',16,TEAL,True)
    text(32,372,'Renewal evidence',16,RUST,True)
    if coherence is not None:
        trace(coherence[keep],328,72,TEAL)
    if restart is not None:
        trace(restart[keep],328,72,RUST)
    pitch = x[keep,-3]*500
    pitch_max = max(300,100*int(np.ceil(pitch.max()/100)))
    trace(pitch/pitch_max,414,74,BLUE,pitch>0)
    text(32,439,'Tracked F0',16,BLUE,True)
    text(32,464,f'0–{pitch_max} Hz',15)
    y = 503
    for name,color,spans in lanes:
        text(32,y+10,name,16,color,True)
        draw.line((left,y+24,right,y+24),fill='#dee5ed')
        for u,v,label in spans:
            if u is None or v is None or u>=b or v<=a:
                continue
            lo,hi = screen(u),screen(v)
            draw.rounded_rectangle((lo,y,max(lo+1,hi-1),y+22),radius=3,fill=color)
            if label and 8*len(label)<hi-lo-6:
                text((lo+hi)/2,y+11,label,14,'white',anchor='mm')
        y+=31
    for frac in np.linspace(0,1,7):
        sample = a+(b-a)*frac
        pos = screen(sample)
        draw.line((pos,y,pos,y+6),fill=DARK)
        text(pos,y+23,f'{(sample+origin)/rate:.2f}',15,anchor='mm')
    text(32,y+23,'Seconds',16,bold=True)
    img.save(path)


def rows_for_word(word,offset):
    return [(g['startSample']-offset,g['endSample']-offset,g['family'])
            for g in word['soundGroups'] if g['startSample'] is not None]


def main(out):
    figures = out/'figures'
    figures.mkdir()
    catalogue = []
    internal = read(out/'internal.json')
    examples = {}
    for q in internal['rows']:
        if q['condition']!='predicted':
            continue
        examples.setdefault((q['fixture'],q['wordId']),[]).append(q)
    def count(rows,tag):
        return sum(abs(one[tag][j]-one['reference'][j])*1000/one['rate']<=30
                   for one in rows for j in (0,1) if one[tag][j] is not None)
    ranked = sorted(examples.values(),key=lambda g:(count(g,'Bjoint')-count(g,'A'),count(g,'Bjoint')))
    for slug,rows,heading,colour in [
            ('internal-success',ranked[-1],'A recovered internal transition',TEAL),
            ('internal-failure',ranked[0],'An internal alignment failure',RUST)]:
        row=rows[0]
        low=min(r['reference'][0] for r in rows)-.10*row['rate']
        high=max(r['reference'][1] for r in rows)+.10*row['rate']
        with np.load(out/'nus'/f'{row["fixture"]}.npz') as raw:
            lanes = [('Predicted word',BLUE,[(*row['outer'],row['word'].replace('|',''))]),
                     ('Phone reference',DARK,[(*r['reference'],r['family']) for r in rows]),
                     ('Fixed inspection',GREY,[(*r['A'],r['family']) for r in rows]),
                     ('Flexible inspection',colour,[(*r['Bjoint'],r['family']) for r in rows])]
            graph(figures/f'{slug}.png',heading,'NUS singing with cached predicted word bounds. Reference labels are shown for scoring.',
                  raw['t'],raw['x'],row['rate'],(int(low),int(high)),lanes,raw['coherence'][:,1],raw['restart'])
        catalogue.append(dict(id=slug,title=heading,condition='NUS predicted word interval'))
    hierarchy = read(out/'hierarchy.json')['clips']
    audit = read(out/'failures.json')['clips']
    s = max(audit['07']['lost'],key=lambda v:max(abs(e['proposalMs']) for e in v['errors']))
    for slug,k,record,title,note in [
        ('single-file-regression','07',s,'Single File · word boundary regression',
         'E18 crosses the tolerance on a previously correct word. E19 keeps the published word interval.')]:
        clip = hierarchy[k]
        rate,origin = clip['masterRate'],clip['excerptOriginSample']
        a,b = [round(q*rate)-origin for q in record['reference']]
        w = clip['words'][record['index']]
        near = clip['words'][max(0,w['id']-2):w['id']+3]
        lanes=[('Hand-timed word',DARK,[(a,b,record['word'])]),
               ('Native words',BLUE,[(v['startSample']-origin,v['endSample']-origin,v['text']) for v in near]),
               ('E18 shifted word',RUST,[(round(record['proposal'][0]*rate)-origin,
                                          round(record['proposal'][1]*rate)-origin,record['word'])]),
               ('E19 syllables',PLUM,[(q['startSample']-origin,q['endSample']-origin,'syllable')
                                     for q in w['syllables'] if q['startSample'] is not None]),
               ('E19 sound groups',TEAL,rows_for_word(w,origin))]
        with np.load(R/f'runs/e12/{k}.npz') as raw,np.load(E18/f'{k}.evidence.npz') as e:
            graph(figures/f'{slug}.png',title,note,e['samples'],raw['x'],rate,
                  (a-round(.36*rate),b+round(.36*rate)),lanes,e['coherence'][:,1],e['restart'],origin)
        catalogue.append(dict(id=slug,title=title,condition='Original hand-timed song'))
    # Show observed syllable hypotheses next to unresolved syllables and whole-word fallback.
    k = '04'
    clip = hierarchy[k]
    example = next(w for w in clip['words'] if any(s['startSample'] is not None for s in w['syllables']))
    rate, origin = clip['masterRate'], clip['excerptOriginSample']
    a,b = example['startSample']-origin,example['endSample']-origin
    angle = [('Published word',BLUE,[(a,b,example['text'])]),
             ('Syllable hypothesis',PLUM,[(u['startSample']-origin,u['endSample']-origin,'syllable')
                                     for u in example['syllables'] if u['startSample'] is not None]),
             ('Sound hypotheses',TEAL,rows_for_word(example,origin))]
    heading = 'Unlucky · local resolution fallback'
    with np.load(R/f'runs/e12/{k}.npz') as raw,np.load(E18/f'{k}.evidence.npz') as e:
        graph(figures/'resolution.png',heading,
              'A partially supported syllable remains visible for review. The published word interval stays fixed.',
              e['samples'],raw['x'],rate,(a-round(.22*rate),b+round(.22*rate)),
              angle,e['coherence'][:,1],e['restart'],origin)
    catalogue.append(dict(id='resolution',title=heading,condition='Fixed published word with partial evidence'))
    catalog = read(out/'controls.json')['cases']
    for k in ('eeps','yodel','slow','firework','chant','repeats'):
        d = catalog[k]
        a,b = d['span']
        rate = d['masterRate']
        if k=='chant':
            repeat = d['repeat']['hypothesis']['span']
            lanes = [('Repeat-window hypothesis',PLUM,[(repeat[0]-a,repeat[1]-a,'candidate repeat')])]
        elif k=='slow':
            lanes = [('Sustained vowel inspected',PLUM,[(209*rate-a,215*rate-a,'reference inspection window')])]
        else:
            lanes = []
        lanes += [('State-change evidence',TEAL,[(s-a,s-a+rate//75,'') for s in d['articulationCandidates']]),
                  ('Restart alternatives',RUST,[(s-a,s-a+rate//65,'') for s in d['restartAlternatives']])]
        with np.load(R/f'runs/e10/{k}.npz') as x,np.load((R/'runs/e16/passages'/f'{k}.npz')) as e:
            graph(figures/f'{k}.png',d['name'],d['qualification'],x['t'],x['x'],rate,(0,b-a),
                  lanes,e['coherence'][:,1],e['state'],a)
        catalogue.append(dict(id=k,title=d['name'],condition='Unassigned acoustic evidence'))
    for k,title in [('no','Now or Later · repeated No'),('pseudo','Maybe One More · pseudo-Polish')]:
        case = catalog[k]
        a,b=case['span']
        track='03' if k=='no' else '01'
        with np.load(R/f'runs/e12/{track}.npz') as raw,np.load(E18/f'{track}.evidence.npz') as e:
            origin=int(raw['t'][0])
            if k=='no':
                lanes=[('Heard word intervals',DARK,[(x-origin,y-origin,'No') for x,y in case['reference']]),
                       ('Independent spans',TEAL,[(x-origin,y-origin,'') for x,y in case['selected']])]
            else:
                clip=hierarchy[track]
                lanes=[('Independent spans',TEAL,[(u['startSample']-origin,u['endSample']-origin,'')
                                                 for u in clip['events'] if u['selectedAcoustically']])]
            graph(figures/f'{k}.png',title,'Acoustic intervals remain accessible without assigning a lyric.',
                  e['samples'],raw['x'],48000,(a-origin,b-origin),lanes,e['coherence'][:,1],e['restart'],origin)
        catalogue.append(dict(id=k,title=title,condition='Non-lexical or repeated phrase'))
    meta = read(R/'runs/e11/overlap.clip.json')
    lane_files = out/'natural'
    if (lane_files/'overlap-lead.npz').exists() and (lane_files/'overlap-backing.json').exists():
        ordered = [(round(u['start']*48000),round(u['end']*48000),u['text']) for u in meta['words']]
        lanes = [('Native words',BLUE,ordered[::2]),('Native words',GREY,ordered[1::2])]
        for role,colour in [('lead',TEAL),('backing',PLUM)]:
            v = read(lane_files/f'overlap-{role}.json')
            selected = [u for u in v['candidates'] if u['selected'] and u['start']<4*48000]
            name = role.capitalize()+' protected'
            if not selected:
                selected = sorted(v['candidates'],key=lambda u:-u['score'])[:14]
                name = role.capitalize()+' alternatives'
            lanes.append((name,colour,[(u['start'],u['end'],'') for u in selected]))
        with np.load(lane_files/'overlap-lead.npz') as current:
            graph(figures/'word-overlap.png','O Come, Save Me · overlapping word and backing evidence',
                  'The lead spectrum shares the clock with an independently analysed backing lane.',
                  current['samples'],current['x'],48000,(0,4*48000),lanes,
                  current['coherence'][:,1],current['restart'],meta['originSample'])
        catalogue.append(dict(id='word-overlap',title='O Come, Save Me · overlapping junction',
                              condition='Independent lead and backing'))
    save(out/'figures.json',catalogue)
    links = ''.join(f'<li><a href="#{escape(p["id"])}">{escape(p["title"])}</a></li>' for p in catalogue)
    panels = ''.join(f'<figure id="{escape(p["id"])}"><img src="figures/{escape(p["id"])}.png" '
                     f'alt="{escape(p["title"])}" loading="lazy"><figcaption>{escape(p["condition"])}'
                     '</figcaption></figure>' for p in catalogue)
    (out/'preview.html').write_text('''<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Protoke E19 · Acoustic ownership microscope</title>
<style>body{margin:0;background:#f0f3f8;color:#17243a;font:16px/1.5 system-ui}
main{max-width:1450px;margin:auto;padding:2rem}h1{font-size:clamp(2rem,4vw,3rem);margin:.1em 0}
ul{display:flex;flex-wrap:wrap;gap:.45rem 1rem;margin:1.6rem 0;padding-left:1rem}
a{color:#125d86}figure{margin:1rem 0 2rem;background:white;border:1px solid #d5deeb;border-radius:12px;overflow:hidden}
img{display:block;width:100%;height:auto}figcaption{padding:.75rem 1rem;color:#40516d}</style>
<main><h1>Acoustic ownership microscope</h1>
<p>Inspect word bounds, internal evidence and unresolved acoustic events on their source clocks.</p>
<nav aria-label="Cases"><ul>'''+links+'</ul></nav>'+panels+'</main></html>',encoding='utf-8')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
