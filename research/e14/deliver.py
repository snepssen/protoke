"""Write the selected acoustic layer and per-clip timing comparisons."""
from collections import Counter
import sys
from pathlib import Path
from sound_inputs import read,save,require


def show(sample,rate):
    return '—' if sample is None else f'{1000*sample/rate:.1f}'


def clean(text):
    return str(text).replace('|','&#124;').replace('\n',' ')


def contact(delta,rate):
    return 'separation' if delta>.003*rate else 'overlap' if delta<-.003*rate else 'contact'


def main(root):
    output=root/'followup'
    rows=read(output/'candidate-layer.json')
    audit=read(output/'interval-comparison.json')
    lexical=read(output/'lexical.json')
    result={}
    contact_counts={key:Counter() for key in ('greedy','prior','selective')}
    lines=['# E14 • Annotated and predicted intervals','',
           'Local milliseconds. Each method column shows a unique matched interval with both edges within 30 ms. '
           'A dash means no eligible complete match. The acoustic layer contains the unpaired edges and alternatives.','']
    for name,row in sorted(rows.items()):
        rate=row['rate']
        offset=row['offset']
        chosen=row['branches']['selective']
        lang=lexical[name]['E14']['selective']
        units=[dict(u,masterStart=offset+u['start'],
                    masterEnd=offset+u['end'] if u['end'] is not None else None) for u in chosen['units']]
        releases=[dict(id=f'{name}.release.{s}',start=None,end=s,masterStart=None,
                       masterEnd=offset+s,source='unknown') for s in chosen['openReleases']]
        ids={u['id'] for u in units}
        require(len(ids)==len(units) and all(set(w['occurrenceIds'])<=ids for w in lang['words']),name)
        result[name]=dict(rate=rate,masterOffset=offset,clipFrames=row['frames'],track=row['track'],
                          perceivedSource=row['source'],outsideOccurrences='unknown',
                          occurrences=units,openReleases=releases,provisionalStarts=chosen['provisionalStarts'],
                          recognisedWords=lang['words'],optionalLyricSkips=lang['possibleSkips'])
        ref=audit[name]
        ref_events=ref['reference']
        methods=('greedy','joint','prior','selective')
        lines.extend([f"## {name} · {ref['song']} · {offset/rate:g} s",'',
                      '|Ref|Heard|Reference|E13 greedy|Joint|Greedy prior|Selective|',
                      '|---|---|---|---|---|---|---|'])
        for e in ref_events:
            parts=[]
            for tag in methods:
                m=ref['methods'][tag]['matches'].get(str(e['id']))
                parts.append('—' if m is None else f"{show(m['start'],rate)}–{show(m['end'],rate)}")
            lines.append(f"|{e['id']}|{clean(e['label'])}{' (unsure)' if e['uncertain'] else ''}|"
                         f"{show(e['start'],rate)}–{show(e['end'],rate)}|"+'|'.join(parts)+'|')
        for tag in contact_counts:
            matches=ref['methods'][tag]['matches']
            for a,b in zip(ref_events,ref_events[1:]):
                gap=b['start']-a['end']
                if abs(gap)>.085*rate or a['uncertain'] or b['uncertain']:
                    continue
                x,y=matches.get(str(a['id'])),matches.get(str(b['id']))
                truth=contact(gap,rate)
                predicted=contact(y['start']-x['end'],rate) if x and y else 'unmatched'
                contact_counts[tag][truth+' / '+predicted]+=1
        lines.append('')
    save(root/'acoustic-layer.json',dict(schema='protoke.research.sounds/1',variant='selective-recovery',
         units='integer samples',clips=result))
    save(root/'contact-scores.json',contact_counts)
    (root/'Clips.md').write_text('\n'.join(lines)+'\n')


if __name__=='__main__':
    main(Path(sys.argv[1]))
