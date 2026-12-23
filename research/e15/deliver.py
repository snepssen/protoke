"""Publish the count-matched open-release branch and its comparison with E13 and E14."""
from pathlib import Path
import sys
from sound_inputs import W, read, save


def place(sample,rate):
    return '—' if sample is None else f'{1000*sample/rate:.1f}'


def main(out):
    layer=read(out/'candidate-layer.json')
    audit=read(out/'interval-comparison.json')
    cached=read(W/'acoustic.json')
    donor=read(out/'donor-probe.json')['clips']
    timelines={variant:{} for variant in ('E15open','donorProbe')}
    lines=['# E15 • Complete interval comparison','',
           'Local milliseconds. The method columns use the same per-clip quota. '
           'A dash means no unique eligible match within 30 ms at both edges.','']
    for name,row in sorted(layer.items()):
        rate=row['rate']
        offset=row['masterOffset']
        variants={'E15open':row['branches']['E15open'],'donorProbe':donor[name]['proposals']}
        for variant,spans in variants.items():
            proposal={p['start']:p for p in spans}
            occurrences=[]
            for attack in row['attacks']:
                a=attack['start']
                selected=proposal.get(a)
                end=selected['end'] if selected else None
                occurrences.append(dict(id=attack['id'],start=a,end=end,masterStart=offset+a,
                    masterEnd=None if end is None else offset+end,identity='unknown',
                    releaseConfidence=None if selected is None else selected['confidence'],
                    releaseSource=None if selected is None else selected['source'],
                    alternativeReleases=row['alternatives'].get(str(a),[])))
            assigned={u['end'] for u in occurrences if u['end'] is not None}
            open_releases=sorted(set(cached[name]['edges']['learned'][1])-assigned)
            timelines[variant][name]=dict(rate=rate,masterOffset=offset,track=row['track'],outsideOccurrences='unknown',
                                completeBudget=len(proposal),occurrences=occurrences,
                                openReleases=[dict(id=f'{name}.release.{b}',start=None,end=b,masterEnd=offset+b)
                                              for b in open_releases])
        r=audit[name]
        probes=r['methods']
        probes['donorProbe']=donor[name]['methods']['donorProbe']
        lines.extend([f"## {name} · {r['song']} · {r['quota']} complete proposals per method",'',
                      '|Ref|Heard|Reference|E13|E14 native rank|E15 open repair|E15 stricter donor|',
                      '|---|---|---|---|---|---|---|'])
        for e in r['reference']:
            label=e['label'].replace('|','&#124;').replace('\n',' ')
            if e['uncertain']:
                label+=' (unsure)'
            fields=[]
            for tag in ('E13','E14native','E15open','donorProbe'):
                found=probes[tag]['matched'].get(str(e['id']))
                fields.append('—' if found is None else
                              f"{place(found['start'],rate)}–{place(found['end'],rate)}")
            lines.append(f"|{e['id']}|{label}|{place(e['start'],rate)}–{place(e['end'],rate)}|"
                         +'|'.join(fields)+'|')
        lines.append('')
    for variant,clips in timelines.items():
        name='acoustic-layer.json' if variant=='E15open' else 'acoustic-layer-strict.json'
        save(out/name,dict(schema='protoke.research.sounds/1',units='integer samples',
                           variant=variant,clips=clips))
    (out/'Clips.md').write_text('\n'.join(lines)+'\n')


if __name__=='__main__':
    main(Path(sys.argv[1]))
