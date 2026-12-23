"""Full-song native signal analysis and a mechanically verified E22 display snapshot."""
from collections import Counter
import os
from pathlib import Path
import sys
import time

import soundfile as sf
from audit20 import window_for
from fusion22 import accepted, published_view
from orthography22 import map_word, mode_segments, clusters_for, UNKNOWN_RANGES
from parity23 import invoke
from sound_inputs import R, digest, read, save

SONGS={
    '01':'Maybe One More','02':'O Come, Save Me','05':'Verdict Garbage',
    '07':'Single File','08':'The Courtesy Forecast','calm':'Calm Before the Boom',
    'poor':'Poor Decision','birthday':'Karubi Birthday'
}


def snapshot(out):
    old=read(R/'runs/e20/adaptive.json')['clips']
    strict=read(R/'runs/e22/song-diagnostics.json')['additive']
    catalog={s['song']:s for s in read(R/'corpora/suno-sources.json')['songs']}
    destination=out/'pilot-cache'/'acoustic-pilot-v1'/'projection'
    destination.mkdir(parents=True,exist_ok=True)
    words_by_clip={}
    glyphs=clusters_for(w['text'] for c in old.values() for w in c['words'])
    metadata={}
    for k,data in old.items():
        name=data['recording']
        a=Path(catalog[name]['master']['path'])
        info=sf.info(a)
        assert info.samplerate==data['masterRate']
        rate=info.samplerate
        origin=data['excerptOriginSample']
        _,w=window_for(k)
        active=[accepted(q) for q in data['words']]
        for items in active:
            for e in items.values():
                e['proposal']='E20-protected'
        for change in strict[k]['changes']:
            edge=change['edge']
            slot=(edge['group'],edge['side'])
            assert slot not in active[change['word']]
            active[change['word']][slot]=edge
        projected=[]
        count=Counter()
        for word,edges in zip(data['words'],active):
            view=published_view(word,edges,w,origin)
            p=word['publishedWord']
            start,end=p['startSample'],p['endSample']
            normal=(word['phoneticPath']['text'] or word['text']).casefold()==word['text'].casefold()
            language=None if not normal or any(start/rate<hi and end/rate>lo
                                  for lo,hi in UNKNOWN_RANGES.get(k,[])) else 'en-US'
            ortho=map_word(glyphs[view['text']],view['groups'],language,
                      reduced=word['phoneticPath']['source'].startswith(('reduction','reduced')))
            pieces=mode_segments(view,ortho)
            text=view['text']
            display={}
            for mode in ('syllable','sound','mixed'):
                if len(pieces[mode])<=1:
                    continue
                count[mode+'Words']+=1
                display['adaptive' if mode=='mixed' else mode]=[
                    dict(startSample=part['startSample'],endSample=part['endSample'],
                         text=''.join(c['text'] for c in ortho['graphemes'][slice(*part['graphemeRange'])]),
                         startKind=part['startKind']) for part in pieces[mode]
                ]
            count['sourceWords']+=1
            count['wordsWithLandmarks']+=bool(edges)
            count['acceptedLandmarks']+=len(edges)
            count[view['resolution']]+=1
            count['soundGroupsUnavailable']+=sum(not g['occurrenceIds'] and not any(g['independentlyLocalised'].values())
                                                for g in view['groups'])
            if display:
                projected.append(dict(text=text,startSample=start,endSample=end,presentation=display))
        assert count['wordsWithLandmarks']==strict[k]['coverage']['wordsWithLandmarks']
        assert count['acceptedLandmarks']==strict[k]['coverage']['landmarks']
        identity=digest(a)
        assert identity==catalog[name]['master']['sha256']
        file=destination/(identity+'.json')
        document=dict(schema='protoke.e23.protected-projection/1',policy='E22-strict-additive',
            researchCommit='6318b9f',audioSHA256=identity,masterRate=rate,masterSamples=info.frames,
            evidenceSHA256=digest(R/'runs/e22/song-diagnostics.json'),
            words=projected)
        save(file,document)
        metadata[k]=dict(song=name,sourceSeconds=info.duration,snapshot=str(file.relative_to(out)),
                         coverage=count,span=[origin,origin+data['sampleFrameCount']])
        words_by_clip[k]=[dict(text=v['text'],start=v['publishedWord']['startSample']/rate,
                               end=v['publishedWord']['endSample']/rate)
                          for v in data['words']]
    save(out/'strict-projection.json',dict(clips=metadata,qualification='From archived E22 strict decisions. No native reassociation.'))
    return metadata,words_by_clip


def repertoire():
    catalog={s['song']:s for s in read(R/'corpora/suno-sources.json')['songs']}
    files={}
    for key,name in SONGS.items():
        if key in ('poor','birthday'):
            continue
        files[key]=(Path(catalog[name]['master']['path']),
                    R/'derived/registered'/name/'lead.wav','lead')
    files['poor']=(Path(catalog['Maybe One More']['master']['path']).parents[1]/'FUN/Poor Decision.wav',
                  R/'cache/vocals/Poor Decision-474ad370ecc6d2b0.wav','extracted')
    birthday=sorted((R/'cache/vocals').glob('Karubi Birthday-*.wav'))[0]
    files['birthday']=(birthday,None,'cached extracted vocal without a verified mix association')
    return files


def full_songs(out,projections):
    files=repertoire()
    cache=out/'pilot-cache'/'acoustic-pilot-v1'/'native'
    weights=out/'private-weights.json'
    cold=out/'full-song-native'
    cold.mkdir(exist_ok=True)
    results={}
    named_windows={'01':{'fireworks':[121.6,124.25],'repeats':[195,205]},
                   '02':{'counterLines':[228,236]},'05':{'sustain':[209,215]},
                   '07':{'yodel':[58.8,63.8]},'08':{'chant':[289,312]},
                   'poor':{'eeps':[40,49],'chops':[62,74]},'birthday':{'birthday':[46,55]}}
    for key,(mix,stem,lane) in files.items():
        secs=sf.info(mix).duration
        distinct=stem
        offset_unverified=False
        if stem and abs(sf.info(stem).duration-secs)>.075:
            # Keep two independent clocks when a stem is not a proven full-rate registration.
            distinct=None
            offset_unverified=True
        target=cold/f'{key}-main.json'
        options=('--cache',str(cache)) + (('--voice',str(distinct),'--lane',lane) if distinct else ())
        primary=invoke(mix,target,weights,1024,options)
        warm=invoke(mix,cold/f'{key}-warm.json',weights,1440,options)
        assert warm['cacheHit'] and primary['analysis']==warm['analysis']
        (cold/f'{key}-warm.json').unlink()
        variants={}
        alt=[]
        if key=='01':
            alt.append(('mix',mix,None))
        if key=='02':
            alt.append(('backing',mix,R/'derived/registered'/SONGS[key]/'backing.wav'))
        if offset_unverified and stem:
            alt.append(('extracted-own-clock',stem,None))
        for kind,src,voice in alt:
            options=('--voice',str(voice),'--lane',kind) if voice else ()
            variants[kind]=invoke(src,cold/f'{key}-{kind}.json',weights,1024,options)
        report=primary['analysis']
        rate=report['rate']
        passages={}
        for tag,(a,b) in named_windows.get(key,{}).items():
            e=[v for v in report['events'] if a<=v['sample']/rate<b]
            trace=[v for v in report['trajectory'] if a<=v['sample']/rate<b]
            pitches=[v['pitchHz'] for v in trace if v.get('pitchHz')]
            passages[tag]=dict(span=[a,b],events=Counter(v['role'] for v in e),pitchHzRange=[
                min(pitches),max(pitches)] if pitches else None,
                peakFrication=max((v['frication'] for v in trace if v.get('frication') is not None),default=None),
                peakRenewal=max((v['renewal'] for v in trace if v.get('renewal') is not None),default=None),
                identity=None)
        results[key]=dict(song=SONGS[key],masterSeconds=secs,source=str(mix),sourceSHA256=report['audioIdentity'],
            registeredStem=str(distinct) if distinct else None,stemIdentity=report['laneIdentity'],
            lane=report['lane'],differentStemClock=offset_unverified,
            events=Counter(q['role'] for q in report['events']),unassignedNativeObservations=len(report['events']),
            evidence=str(target.relative_to(out)),traceFrames=len(report['trajectory']),
            coldSeconds=primary['seconds'],coldCacheHit=primary['cacheHit'],cacheSeconds=warm['seconds'],
            peakRSSBytes=primary['peakRSSBytes'],cachedPeakRSSBytes=warm['peakRSSBytes'],knownPassages=passages,
            strictReference=projections.get(key), variants={name:dict(
                eventCount=len(value['analysis']['events']),lane=value['analysis']['lane'],
                audioIdentity=value['analysis']['audioIdentity'],laneIdentity=value['analysis']['laneIdentity'],
                rate=value['analysis']['rate'],seconds=value['seconds']) for name,value in variants.items()})
        print(key,SONGS[key], round(secs,1),len(report['events']),primary['seconds'],flush=True)
        save(out/'full-song.json',results)


if __name__=='__main__':
    out=Path(sys.argv[1])
    projections,baseline=snapshot(out)
    save(out/'reference-words.json',baseline)
    if '--projection-only' not in sys.argv:
        full_songs(out,projections)
