"""Pack the comparison and render a frozen research appendix."""
from collections import defaultdict
from pathlib import Path
import sys
from internal19 import aggregate
from sound_inputs import read, save


def table(head, rows):
    def item(v):
        return f'{v:.3f}' if isinstance(v,float) else str(v)
    return '\n'.join(['| '+' | '.join(head)+' |','|'+'---|'*len(head),
                      *['| '+' | '.join(map(item,row))+' |' for row in rows]])


def main(out):
    w = read(out/'word-benchmark.json')
    internal = read(out/'internal.json')
    controls = read(out/'controls.json')
    case = read(out/'failures.json')
    rows = internal['rows']
    by_take = defaultdict(list)
    for row in rows:
        take = row['clip'].split(':')[0]
        if row['condition']=='predicted':
            by_take[take].append(row)
    internal['takesPredicted'] = {k:{m:aggregate(v,m) for m in ['A','Bjoint','Bagreement']}
                                  for k,v in by_take.items()}
    del internal['rows']
    save(out/'benchmark.json', dict(word=w,internal=internal,baseline=read(out/'baseline.json'),
        controls=controls,regressionCategories=case['categories'],
        artifacts=dict(rawInternalRows='internal.json',rawWordFailures='failures.json',
                       wordRelations='junctions.json',hierarchy='hierarchy.json')))

    sections = ['# Frozen E19 benchmark appendix', '## Correction workload by excerpt']
    sections.append(table(['Song','Native 100','E13 100','E18 100','C raw 100',
                           'C raw broken','C raw fixed','C accepted 100'],[
        [k,*[p[tag]['timing']['100']['work'] for tag in ('native','E13','E18','Cproposal')],
         p['Cproposal']['timing']['100']['wordLost'],p['Cproposal']['timing']['100']['wordGained'],
         p['Caccepted']['timing']['100']['work']] for k,p in w['perSong'].items()]))
    sections.append('## Outer-boundary timing in milliseconds')
    sections.append(table(['Partition','Method','Fix 50','Fix 100','Fix 200','Onset median','Onset P90',
                          'Onset P95','Release median','Release P90','Release P95'],[
        [split,method,*[v['timing'][ms]['work'] for ms in ('50','100','200')],
          *v['startErrorMs'],*v['endErrorMs']] for split,paths in w['splits'].items()
         for method,v in paths.items() if method!='A']))
    sections.append('## Internal edges, precision and recall')
    sections.append(table(['Anchor','Method','Predicted','Reference','Hits 20','Precision 20',
           'Recall 20','Hits 30','Precision 30','Recall 30','Hits 50','Precision 50','Recall 50',
           'Both edges ≤30','Predicted groups','Reference groups'],
        [[condition,method,v['predictedEdges'],v['referenceEdges'],
          *[v['edges'][ms][key] for ms in ('20','30','50') for key in ('hits','precision','recall')],
          v['groups']['30']['bothHits'],v['predictedGroups'],v['referenceGroups']]
         for condition,outcomes in internal['byCondition'].items() for method,v in outcomes.items()]))
    sections.append('## Predicted anchors by NUS take')
    sections.append(table(['Take','Method','Predicted','Reference','Hits 30','Both edges ≤30'],[
        [key,m,v['predictedEdges'],v['referenceEdges'],v['edges'][30]['hits'],v['groups'][30]['bothHits']]
        for key,d in internal['takesPredicted'].items() for m,v in d.items()]))
    sections.append('## Fixed-boundary hierarchical coverage')
    sections.append(table(['Song','Words','Sound-group fallback level','Syllable fallback level',
                           'Word fallback level','Protected unassigned'],
        [[k,v['wordCount'],v.get('sound-group',0),v.get('syllable',0),v.get('word',0),
          v['unresolvedProtectedEvents']] for k,v in w['coverage']['perSong'].items()]))
    print('\n\n'.join(sections))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
