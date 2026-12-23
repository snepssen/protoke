"""Diagnostic charts on native observation grids. No resynthesis or inferred labels."""
import sys
from pathlib import Path
import numpy as np
from PIL import Image,ImageDraw,ImageFont
from sound_inputs import W,R,ORIGINAL,read

DARK='#15213a'
BLUE='#2774ba'
AMBER='#d76720'
TEAL='#008674'
LEFT,RIGHT=158,1420


def figure(out,key,title,note):
    clip=key.startswith('T')
    if clip:
        r=next(r for r in read(ORIGINAL/'master.json') if r['clip']==key)
        sr=r['rate']
        events=r['events']
        starts=read(out/'predictions.json')[key]['state']['edges'][0]
        old=read(out/'paths.json')['E15strict'][key]
        source=W/f'{key}.npz'
        trace=out/f'{key}.npz'
        origin,end=0,2.4
    else:
        r=read(out/'controls.json')['passages'][key]
        sr=48000
        origin,end=r['start'],r['end']
        starts=r['attacks']['state']
        source=R/f'runs/e10/{key}.npz'
        trace=out/f'passages/{key}.npz'
    width=RIGHT-LEFT
    def pos(sample):
        return LEFT+round(width*sample/sr/(end-origin))
    with np.load(source) as f:
        x,t=f['x'],f['t']
    with np.load(trace) as f:
        c=f['coherence'][:,1]
        loss=f['state']
    img=Image.new('RGB',(1480,695 if clip else 586),'white')
    d=ImageDraw.Draw(img)
    def text(x,y,s,size=17,color=DARK,bold=False,anchor='lm'):
        file='Arial Bold' if bold else 'Arial'
        font=ImageFont.truetype('/System/Library/Fonts/Supplemental/'+file+'.ttf',size)
        d.text((x,y),s,font=font,fill=color,anchor=anchor)
    text(32,35,title,29,bold=True)
    text(32,73,note,19)
    z=np.clip((x[:,40:60].T[::-1]+70)/64,0,1)
    palette=np.array([[12,21,46],[41,55,104],[69,116,158],[48,190,181],[255,224,131],[255,248,213]])
    rgb=np.stack([np.interp(z,np.linspace(0,1,6),col) for col in palette.T],-1)
    img.paste(Image.fromarray(rgb.astype('uint8')).resize((width,174),Image.Resampling.NEAREST),(LEFT,104))
    text(28,172,'20 mel bands',16,bold=True)
    text(28,195,'22 ms window',16)
    text(28,219,'Low at base',15)
    for y in (291,391):
        d.rectangle((LEFT,y,RIGHT,y+86),fill='#f0f4f9')
        d.line((LEFT,y+43,RIGHT,y+43),fill='#d8e1eb')
    text(28,313,'Coherence',17,TEAL,True)
    text(28,337,'Change',17,AMBER,True)
    text(28,360,'0 to 1',15)
    text(28,419,'Voiced F0',17,BLUE,True)
    limit=max(400,int(np.ceil(x[:,-3].max()*5))*100)
    text(28,446,f'0 to {limit} Hz',15)
    for a in starts:
        xx=pos(a)
        d.line((xx,104,xx,277),fill='#fff5ed',width=1)
        d.line((xx,290,xx,477),fill='#efb589',width=1)
    def draw_line(values,y,colour,mask):
        points=[]
        for i,v in enumerate(values):
            if mask[i]:
                points.append((pos(t[i]),y+85-round(84*np.clip(v,0,1))))
            else:
                if len(points)>1:
                    d.line(points,fill=colour,width=3)
                points=[]
        if len(points)>1:
            d.line(points,fill=colour,width=3)
    draw_line(c,291,TEAL,t>=0)
    draw_line(loss,291,AMBER,t>=0)
    draw_line(x[:,-3]*500/limit,391,BLUE,(x[:,-4]>.5)&(x[:,-3]>0))
    y=490
    if clip:
        for i,(label,spans,colour) in enumerate([
            ('Heard',[(e['start'],e['end'],e['label']) for e in events],DARK),
            ('E15 strict',[(a,b,'') for a,b in old],BLUE),
            ('State',[(a,b,'') for a,b in zip(starts,starts[1:])],TEAL)]):
            text(28,y+14,label,17,colour,True)
            for a,b,name in spans:
                lo,hi=pos(a),pos(b)
                d.rectangle((lo,y,max(lo,hi-2),y+27),fill=colour)
                if len(name)*9<hi-lo-3:
                    text((lo+hi)//2,y+14,name,15,'white',anchor='mm')
            y+=36
    for fraction in np.linspace(0,1,9):
        xx=LEFT+width*fraction
        d.line((xx,y,xx,y+6),fill=DARK)
        text(xx,y+22,f'{origin+fraction*(end-origin):.2f}',16,anchor='mm')
    text(28,y+22,'Seconds',16,bold=True)
    text(LEFT,y+59,'Vertical lines mark candidate state changes.  Bright bands indicate stronger energy.  Gaps in F0 indicate no tracked pitch.',16)
    img.save(out/'figures'/f'{key}.png')


def main(out):
    (out/'figures').mkdir()
    for key,title,note in [
        ('T02','T02    /    A fused word and a weak release','The state change at 1.175 s supports a split. The following “be” runs too long. E15 retains its earlier release.'),
        ('T43','T43    /    Repeated da and duh','A regular change trace separates adjacent sounds even where the predicted family stays vowel-like.'),
        ('T01','T01    /    Repeated u','The model joins several heard repetitions. Pitch movement alone cannot locate every restart.'),
        ('slow','Verdict Garbage    /    Sloooooow','One state cut inside 209–215 s. The moving pitch track is retained independently.'),
        ('yodel','Single File    /    Scat and yodelling','Rapid transitions can reflect a register change, an interruption or a new sound.'),
        ('firework','Maybe One More    /    Firework','Energy and voicing follow different trajectories through this effect.'),
        ('repeats','Maybe One More    /    Modulated repetitions','These are alternative regions for review. The event count has no independent reference.'),
        ('eeps','Poor Decision    /    Eeps','Non-lexical sound candidates remain available without a word assignment.'),
        ('objections','Poor Decision    /    Rhythmic chops','Changes in voicing and envelope are visible independently of text.'),
        ('chant','The Courtesy Forecast    /    Chant','A repeated line is known, but its second timing is unresolved.')]:
        figure(out,key,title,note)


if __name__=='__main__':
    main(Path(sys.argv[1]))
