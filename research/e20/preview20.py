"""Small player comparing three resolutions on a single audio and sample clock."""
from pathlib import Path
import os
import sys
from urllib.parse import quote
import numpy as np
from preview19 import graph, BLUE, TEAL, PLUM, RUST, DARK, GREY
from audit20 import E18,E19
from sound_inputs import R,read,save


def media_url(source, out):
    if not source.is_file():
        raise FileNotFoundError(source)
    return quote(os.path.relpath(source,out),safe='/')


def clip_scene(out, root, baseline, ownership, events, cfg):
    slug,k,title,note,left,right=cfg
    clip=root['clips'][k]
    rate,offset=clip['masterRate'],clip['excerptOriginSample']
    a,b=round(left*rate),round(right*rate)
    visible=[v for v in clip['words'] if v['publishedWord']['endSample']>a and
             v['publishedWord']['startSample']<b]
    clip_ids={v['id'] for v in visible}
    printed=[(v['publishedWord']['startSample']-offset,v['publishedWord']['endSample']-offset,v['text'])
             for v in visible]
    options=[(q['acousticSupport'][0]-offset,q['acousticSupport'][1]-offset,q['text'])
             for q in visible if q['acousticSupport']]
    anchors=[(x['sample']-offset,x['sample']-offset+round(.008*rate),'')
             for w in visible for x in w['landmarks'] if x['accepted']]
    partial=[]
    syllables=[]
    for v in visible:
        if v['resolution']=='whole-word':
            continue
        partial += [(p['startSample']-offset,p['endSample']-offset,
                     'unresolved '+str(len(p['expectedGroups'])) if p['status']=='combined-unresolved' else 'group')
                    for p in v['presentation']]
        syllables += [(p['localisedInternalOnset']-offset,p['localisedInternalOnset']-offset+round(.010*rate),'')
                      for p in v['syllableHypotheses'] if p['localisedInternalOnset'] is not None]
        syllables += [(p['localisedInternalRelease']-offset,p['localisedInternalRelease']-offset+round(.010*rate),'')
                      for p in v['syllableHypotheses'] if p['localisedInternalRelease'] is not None]
    row=baseline['clips'][k]
    old=ownership[k]['priorOneWordRelations']
    conflict=[x for x in old if x['status']=='competing-claim' and
              x['leftWord'] in clip_ids and x['rightWord'] in clip_ids]
    disputed_ids={q for x in conflict for q in x['leftIds']+x['rightIds']}
    disputed=[(events[k][i]['startSample']-offset,events[k][i]['endSample']-offset,'')
              for i in sorted(disputed_ids)]
    unattached=set(clip['unassignedEventIds'])
    independent=[(e['startSample']-offset,e['endSample']-offset,'') for e in row['events']
                 if e['id'] in unattached and e['selectedAcoustically'] and
                 e['endSample']>a and e['startSample']<b]
    lanes=[('Published words',BLUE,printed),('Acoustic support',TEAL,options),
           ('Competing claims',RUST,disputed),('Accepted landmarks',DARK,anchors),
           ('Partial syllable cues',PLUM,syllables),('Adaptive regions',TEAL,partial),
           ('Independent events',GREY,independent)]
    with np.load(R/f'runs/e12/{k}.npz') as raw,np.load(E18/f'{k}.evidence.npz') as data:
        graph(out/'figures'/f'{slug}.png',title,note,data['samples'],raw['x'],rate,
              (a-offset,b-offset),lanes,data['coherence'][:,1],data['restart'],offset)
    ann=read(next((R/'corpora/annotation-e3').glob(k+'*/*annotations.json')))
    bands=[]
    for v in visible:
        p=v['publishedWord']
        strict=row['words'][v['id']]
        complete=[]
        if strict['supportedSoundGroups']:
            for g in strict['soundGroups']:
                complete.append(dict(startSample=g['startSample'],endSample=g['endSample'],
                                     label=g['family']))
        adaptive=[]
        for t in v['presentation'] if v['resolution']!='whole-word' else []:
            joints=t['expectedGroups']
            label=('unresolved · '+str(len(joints))+' groups' if len(joints)>1 else
                    v['phoneticPath']['groups'][joints[0]]['expectedFamily'])
            adaptive.append(dict(startSample=t['startSample'],endSample=t['endSample'],label=label,
                                 startKind=t['startKind'],endKind=t['endKind']))
        bands.append(dict(id=v['id'],text=v['text'],startSample=p['startSample'],endSample=p['endSample'],
                          strict=complete,adaptive=adaptive,resolution=v['resolution']))
    return dict(id=slug,title=title,caption=note,rate=rate,span=[a,b],audioOrigin=0,
                audio=media_url(Path(ann['sources']['lead']['path']),out),
                words=bands,unassignedCount=len(independent),disputed=len(conflict))


def sustained_scene(out):
    origin,end,rate=207,217,48000
    folder=R/'runs/e10'
    with np.load(folder/'slow.npz') as raw,np.load(R/'runs/e16/passages/slow.npz') as e:
        chart=[('Retained sustain',PLUM,[(2*rate,8*rate,'inspection window')]),
               ('State proposals',TEAL,[(s,s+400,'') for s in
                               read(R/'runs/e17/controls.json')['passages']['slow']['state']]),
               ('Restart alternatives',RUST,[(s,s+500,'') for s in
                               read(R/'runs/e17/controls.json')['passages']['slow']['new']])]
        graph(out/'figures'/'sustain.png','Verdict Garbage · extended vowel',
              'Pitch motion and restart candidates remain available without asserting word or phoneme timing.',
              raw['t'],raw['x'],rate,(0,(end-origin)*rate),chart,e['coherence'][:,1],e['state'],origin*rate)
    return dict(id='sustain',title='Verdict Garbage · extended vowel', rate=rate,
                caption='The spectrum and pitch remain available while all three text modes abstain.',
                span=[origin*rate,end*rate],audioOrigin=origin*rate,
                audio=media_url(folder/'slow.wav',out),words=[],unassignedCount=15,disputed=0)


def main(out):
    (out/'figures').mkdir()
    clips=read(out/'adaptive.json')
    baseline=read(E19/'hierarchy.json')
    ownership=read(out/'ownership.json')
    source=baseline['clips']
    events={k:{e['id']:e for e in v['events']} for k,v in source.items()}
    new=clips['clips']
    peak=max(ownership['07']['priorOneWordRelations'],key=lambda x:(
             x['status']=='competing-claim',len(x['leftIds'])+len(x['rightIds'])))
    date=new['07']['words'][peak['leftWord']]['publishedWord']['startSample']/new['07']['masterRate']
    failed=next(w for w in read(E19/'failures.json')['clips']['07']['lost'] if w['word'].lower()=='clocked')
    failure=failed['reference'][0]
    cases=[
      ('ordinary','04','Unlucky · short supported word',
       'Compare whole-word, complete-group and partial display over the same word samples.',79.36,83.8),
      ('dense','07','Single File · competing claims',
       'The amber lane marks acoustic candidates claimed by adjacent words before competition.',date-.42,date+1.65),
      ('repeat','03','Now or Later · repeated No',
       'Short renewals remain independent even when an exact word release is unavailable.',202.28,205.0),
      ('failure','07','Single File · boundary failure',
       'The original word clock is retained. The candidate support does not certify the full pronunciation.',
        failure-.40,failure+1.32)]
    scenes=[clip_scene(out,clips,baseline,ownership,events,cfg) for cfg in cases]+[sustained_scene(out)]
    save(out/'scenes.json',scenes)
    template=Path('preview-template.html').read_text(encoding='utf-8')
    data=(out/'scenes.json').read_text(encoding='utf-8').replace('</',r'<\/')
    (out/'preview.html').write_text(template.replace('/*SCENE_DATA*/',data),encoding='utf-8')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
