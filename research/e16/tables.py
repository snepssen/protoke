"""Generate the compact, non-media appendix from a verified run."""
import sys
from pathlib import Path
from sound_inputs import read


def table(head,rows):
    print('| '+' | '.join(head.split())+' |')
    print('|'+'---|'*len(head.split()))
    for r in rows:
        print('| '+' | '.join(f'{v:.3f}' if isinstance(v,float) else str(v) if v is not None else '–'
                             for v in r)+' |')
    print()


def main(out):
    bench=read(out/'benchmark.json')
    rank=read(out/'rank.json')
    keep=read(out/'retention.json')
    ident=read(out/'recognition.json')
    probe=read(out/'probes.json')
    allmethods={**bench,**probe['results']}
    print('# E16 frozen scores\n\nAll tolerances are in milliseconds. See REPORT.md for denominators and masks.\n')
    for axis in ['start','end']:
        print('## '+axis.title()+' boundaries\n')
        rows=[]
        for k,r in allmethods.items():
            b=r['boundary']
            v=b['30'][axis]
            rows.append([k,v['proposals'],v['unknown'],v['missed'],v['precision'],v['recall'],
                         *[b[t][axis]['f1'] for t in ('10','20','30','50','100')],
                         v['strictF1'],v['medianAbsMs'],v['p90'],v['p95']])
        table('Method N Unknown Miss P30 R30 F10 F20 F30 F50 F100 Strict-F30 Median P90 P95',rows)
    print('## Complete intervals\n\nWeak and absent novelty columns count matches out of 42 and 126. '
          'Contact and overlap count recovered relationships out of 121 and 47.\n')
    data={k:v['interval'] for k,v in allmethods.items()}
    data.update({k:v['scores'] for k,v in rank.items()})
    table('Method N Hit P R Weak Absent Merge Split Contact Overlap',[
        [k,*[s.get(x,0) for x in ('n','hits','precision','recall','weakHit','noAttackHit','merge','split',
                                    'contactHit','overlapHit')]] for k,s in data.items()])
    print('## Preservation\n\nCells give preserved / lost / gained against each comparator.\n')
    def pair(s):
        return f"{s['preserved']} / {s['lost']} / {s['gained']}"
    table('Method E13 E15strict E15add',[[k,*[pair(v[c]) for c in ('E13','E15strict','E15add')]]
          for k,v in {**keep,**{k:v['scores'] for k,v in rank.items()}}.items()])
    print('## Cut budgets\n\nHits / proposals. The reference-assisted column has a per-clip quota totalling 323.\n')
    table('Method 50% 75% 100% 125% 150% Assisted',[[k,*[f"{u['hits']} / {u['n']}" for u in v['budget'].values()],
          v['referenceAssisted']] for k,v in bench.items() if 'budget' in v])
    print('## Complete matches by recording\n')
    table('Recording Reference E13 E15strict E15add State Intact323 Hybrid StateAdd',[
        [song,s['ref'],*[data[k]['bySong'][song]['hits'] for k in
            ('E13','E15strict','E15add','state','intact323','hybrid','stateAdd')]]
        for song,s in data['state']['bySong'].items()])
    print('## Family scores with supplied spans\n\nCells give hits / precision / recall in that order.\n')
    def family(x):
        return '%d / %s / %.3f'%(x['hit'],'–' if x['precision'] is None else '%.3f'%x['precision'],x['recall'])
    combined={**ident['conditional'],**{'balanced-'+k:v for k,v in probe['balanced'].items()}}
    table('Features Hit Coverage Breath Closure Nasal Noise Vowel',[
        [k,v['correct'],v['coverage'],*[family(x) for x in v['classScores'].values()]] for k,v in combined.items()])
    print('## Joint recovery\n\n131 eligible. Coverage counts a matching span and a non-abstained prediction.\n')
    table('Method E13 Continuous Selective Missing Abstain Selective-coverage',[
        [k,*[r['correct'] for r in v.values()],v['selective']['missing'],v['selective']['unknown'],
         v['selective']['coverage']] for k,v in ident['joint'].items()])
    print('## Confusion matrices\n\nRows are reference families. Columns are predictions.\n')
    for k,v in {**combined,**{'state-'+n:r for n,r in ident['joint']['state'].items()}}.items():
        print('### '+k+'\n')
        table('Reference Breath Closure Nasal Noise Vowel Unknown Missing',[
            [family,*vals.values()] for family,vals in v['matrix'].items() if sum(vals.values())])


if __name__=='__main__':
    import contextlib,io
    with contextlib.redirect_stdout(io.StringIO()) as buffer:
        main(Path(sys.argv[1]))
    print(buffer.getvalue().rstrip())
