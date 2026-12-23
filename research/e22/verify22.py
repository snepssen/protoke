"""Check historical inputs, all new timing clocks and deterministic replay."""
from itertools import pairwise
from pathlib import Path
import sys
from sound_inputs import R, digest, read, save

E20=R/'runs/e20'
E21=R/'runs/e21'


def freeze(out):
    files={R/p:s for p,s in read(E21/'inputs.json').items()}
    extra=[E20/'results.sha256',E21/'results.sha256',R/'runs/e19/nus/SAMF-sing-09-40.npz']
    extra+=list((E21/'traces').glob('*.npz'))
    for scene in read(out/'scenes.json'):
        from urllib.parse import unquote
        local=(out/unquote(scene['audio'])).resolve()
        assert local.is_relative_to(R.resolve())
        extra.append(local)
    for p in (E20,E21):
        for line in (p/'results.sha256').read_text(encoding='utf-8').splitlines():
            checksum,leaf=line.split(maxsplit=1)
            assert digest(p/leaf)==checksum
            files[p/leaf]=checksum
    for p in extra:
        files[p]=digest(p)
    checked={str(p.relative_to(R)):value for p,value in sorted(files.items())}
    assert all(digest(p)==value for p,value in files.items())
    save(out/'inputs.json',checked)


def verify(out):
    before=read(E20/'adaptive.json')['clips']
    acoustic=read(R/'runs/e19/hierarchy.json')['clips']
    after=read(out/'fusion.json')['clips']
    ortho=read(out/'orthography.json')['clips']
    reg=read(out/'registry.json')['clips']
    assert len(ortho)==len(after)==len(reg)==8
    word_count=event_count=old_count=0
    for k,c in after.items():
        prev=before[k]
        clock=('recording','masterRate','excerptOriginSample','sampleFrameCount','eventsReference','lane','evidence')
        assert all(c[a]==prev[a] for a in clock)
        assert c['eventsReference']['sha256']==digest(R/'runs/e19/hierarchy.json')
        events={e['id']:e for e in acoustic[k]['events']}
        event_count+=len(events)
        assert set(c['unassignedEventIds'])<=set(events) and c['baselineUnassignedEventIds']==prev['unassignedEventIds']
        for before_word,word,text in zip(prev['words'],c['words'],ortho[k]['words'],strict=True):
            assert before_word['publishedWord']==word['publishedWord']==text['publishedWord']
            assert before_word['id']==word['id']==text['id']
            word_count+=1
            prev_roles={(v['group'],v['side'],v['sample'],tuple(v['occurrenceIds']))
                        for v in before_word['landmarks'] if v['accepted']}
            old_count+=len(prev_roles)
            roles={(v['group'],v['side'],v['sample'],tuple(v['occurrenceIds'])) for v in word['landmarks']}
            assert prev_roles<=roles                 # Observed E22 outcome on frozen karaoke.
            assert len(roles)==len(word['landmarks'])
            for g in word['groups']:
                for v in g['endpointEvidence'].values():
                    original=[events[i] for i in v['occurrenceIds']]
                    assert v['start']==min(e['startSample'] for e in original)
                    assert v['end']==max(e['endSample'] for e in original)
            allowed={v['startSample'] for v in word['presentation'] if v['startKind']=='observed-internal'}
            previous={v['startSample'] for v in before_word['presentation'] if v['startKind']=='observed-internal'}
            assert previous<=allowed
            p=word['publishedWord']
            for segments in text['presentation'].values():
                if not segments:
                    continue
                assert segments[0]['startSample']==p['startSample'] and segments[-1]['endSample']==p['endSample']
                assert all(a['endSample']==b['startSample'] and a['utf16Range'][1]==b['utf16Range'][0]
                           for a,b in pairwise(segments))
                for g in segments:
                    assert g['startKind']!='observed-internal' or g['startSample'] in allowed
                    assert g['interpolation'] is None
    assert (word_count,event_count,old_count)==(1616,11420,1359)
    b=read(out/'benchmark.json')
    assert b['registry']['protected-automatic']==1359
    assert len(read(out/'regression-audit.json')['changes'])==138
    assert b['orthography']['fixtureCorrect']==b['orthography']['fixtureCount']==26
    assert len(list((out/'figures').glob('*.png')))==9
    assert len(read(out/'scenes.json'))==6
    print('Verified exact word timing, all E20 published cuts, original observations, lock regressions and display coordinates.')


def compare(a,b):
    for p in sorted(a.rglob('*')):
        if not p.is_file() or p.name.endswith('-cost.json') or p.name in ('results.sha256','browser.png'):
            continue
        assert digest(p)==digest(b/p.relative_to(a)), p
    print('Independent replay matched all deterministic outputs and figures.')


if __name__=='__main__':
    args=sys.argv[1:]
    if args[0]=='freeze':
        freeze(Path(args[1]))
    else:
        verify(Path(args[0]))
        if len(args)>1:
            verify(Path(args[1]))
            compare(*map(Path,args))
