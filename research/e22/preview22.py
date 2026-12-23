"""Generate an actual-text preview on the original registered media and word clock."""
import json
from pathlib import Path
import sys
from sound_inputs import R, read, save


def main(out):
    old=read(R/'runs/e20/scenes.json')
    display=read(out/'orthography.json')['clips']
    fusion=read(out/'fusion.json')['clips']
    chosen=read(out/'figures.json')['songSupplement']
    by_scene={'ordinary':'04','dense':'07','repeat':'03','failure':'07'}
    figures={'ordinary':'cluster','dense':'clocked','repeat':'repeat','failure':'clocked','sustain':'sustain'}
    scenes=[]
    for scene in old:
        k=by_scene.get(scene['id'])
        words=[display[k]['words'][w['id']] for w in scene['words']] if k else []
        scenes.append(dict(id=scene['id'],title=scene['title'],audio=scene['audio'],
            span=scene['span'],audioOrigin=scene['audioOrigin'],rate=scene['rate'],words=words,
            caption=('Compare whole words and observed internal text transitions on one clock.'
                     if words else 'The continuous articulation and pitch track remain available.'),
            figure='figures/'+figures[scene['id']]+'.png'))
    k,i=chosen['clip'],chosen['word']
    meta=fusion[k]
    word=display[k]['words'][i]
    rate=meta['masterRate']
    a,b=(word['publishedWord'][s] for s in ('startSample','endSample'))
    from urllib.parse import quote
    scenes.insert(0,dict(id='supplement',title=f"{meta['recording']} · {word['text']}",
        audio='../../derived/registered/'+quote(meta['recording'])+'/lead.wav',audioOrigin=0,
        focusWordId=i,
        rate=rate,span=[a-round(.75*rate),b+round(.75*rate)],
        caption='The spectrum shows baseline landmarks and the additional accepted observation.',
        words=[v for v in display[k]['words'] if v['publishedWord']['endSample']>=a-.7*rate and
               v['publishedWord']['startSample']<=b+.7*rate],
        figure='figures/highlighting.png'))
    # Reports retain mapping evidence. The preview needs the render-neutral intervals only.
    for scene in scenes:
        scene['words']=[{key:w[key] for key in ('id','text','publishedWord','presentation')}
                        for w in scene['words']]
    save(out/'scenes.json',scenes)
    template=Path(__file__).with_name('preview22.html').read_text(encoding='utf-8')
    data=json.dumps(scenes,ensure_ascii=False).replace('</','<\\/')
    (out/'preview.html').write_text(template.replace('/*SCENES*/',data),encoding='utf-8')


if __name__=='__main__':
    main(Path(sys.argv[1]))
