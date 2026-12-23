"""Consolidate frozen E20 results and print the numeric appendix."""
from collections import Counter
from pathlib import Path
import sys
from sound_inputs import read,save


def fmt(v):
    if isinstance(v,float):
        return f'{v:.3f}'
    return '—' if v is None else str(v)


def table(headers,rows):
    return '\n'.join(['| '+' | '.join(headers)+' |','|'+'---|'*len(headers),
        *['| '+' | '.join(map(fmt,row))+' |' for row in rows]])


def main(out):
    audit=read(out/'eligibility-audit.json')
    internal=read(out/'internal.json')
    geometry=read(out/'geometry.json')
    adaptive=read(out/'adaptive.json')
    ownership=read(out/'size-sweep.json')
    family=read(out/'families.json')
    controls=read(out/'controls.json')
    baseline=read(out/'baseline.json')
    totals={}
    for size in ('1','3','5'):
        counts=Counter()
        relations=Counter()
        for v in ownership.values():
            values=v[size]
            counts.update({k:values[k] for k in ('observedGroups','supportedLandmarks','wordsWithLandmarks')})
            relations.update(values['relations'])
        totals[size]=dict(**counts,relations=relations)
    coverage={k:v['coverage'] for k,v in adaptive['clips'].items()}
    reference_geometry={}
    for m in ('E19','oneWord','threeWords'):
        counts=Counter()
        for k,r in geometry['perSong'].items():
            counts.update(r['comparison'][m])
        reference_geometry[m]=counts
    benchmark=dict(baseline=baseline,
        eligibilityAudit={k:audit[k] for k in ('total','eligible','single','multiple','criteria',
                            'singleByCriterion','combinations','diagnosticFlags')},
        outsideAudit={k:v for k,v in audit['outside'].items() if k!='rows'},
        timing={k:internal[k] for k in ('byCondition','byTake')},
        ownership=dict(neighbourhoods=totals,geometry=reference_geometry,
                       naturalClusterControl=internal['controls']['summary'],
                       confusablePriorStress=internal['pressure']['summary']),
        hierarchicalCoverage=dict(total=adaptive['totals'],perSong=coverage),
        family=family,controls={k:v for k,v in controls.items() if k!='birthdays'},
        artifacts=dict(audit='eligibility-audit.json',geometry='geometry.json',internal='internal.json',
                       decoder='ownership.json',adaptive='adaptive.json'))
    save(out/'benchmark.json',benchmark)
    sections=['# E20 benchmark appendix',
           '## E19 gate failures',
           table(['Criterion','Any involvement','Only reason'],[
             [k,v,audit['singleByCriterion'].get(k,0)] for k,v in
             sorted(audit['criteria'].items(),key=lambda x:-x[1])]),
           '## Observed internal boundaries',
           'Both-edge counts require both acoustic endpoints of the group. The partial gate publishes '
           'individual internal edges only, so no complete group is implied by these counts.',
           table(['Outer anchors','Method','Predicted','Reference','Hits 20','P20','R20','Hits 30','P30','R30',
                  'Hits 50','P50','R50','Both edges 30'],
                  [[kind,method,q['edges']['n'],q['edges']['reference'],
                      *[q['edges']['tolerances'][ms][x] for ms in ('20','30','50')
                        for x in ('hits','precision','recall')],
                        q['intervals']['tolerances']['30']['hits']]
                   for kind,v in internal['byCondition'].items() for method,q in v.items()]),
           '## Predicted-boundary timing by side',
           table(['Method','Side','Proposed','Reference','Correct 30','Median ms','P95 ms'],[
               [m,side,q['n'],q['reference'],q['tolerances']['30']['hits'],q['medianMs'],q['p95Ms']]
               for m,v in internal['byCondition']['predicted'].items()
               for side,q in (('onset',v['onsets']),('release',v['releases']))]),
           '## Cached predicted words by take',
           table(['Take','A correct','B joint correct','Partial correct','Eligible edges'],[
             [k,*[p[m]['edges']['tolerances']['30']['hits'] for m in ('A','Bjoint','partial')],
              p['partial']['edges']['reference']] for k,p in internal['byTake'].items()]),
           '## Competitive ownership after decoding',
           table(['Word horizon','Conflicting pairs','Independent overlap hypotheses','Observed groups',
                  'Accepted edges','Words with accepted edges'],[
             [q,v['relations'].get('competing-claim',0),v['relations'].get('independent-overlap',0),
              v['observedGroups'],v['supportedLandmarks'],v['wordsWithLandmarks']] for q,v in totals.items()]),
           '## Confusable same-family priors',
           table(['Word horizon','Reference groups','Predicted','Both edges correct','Wrong neighbour','Competing pairs'],
             [[m,v['reference'],v['predicted'],v['both30'],v['falseAdjacent'],v['conflicts']]
              for m,v in internal['pressure']['summary'].items()]),
           '## Coverage on the karaoke excerpts',
           table(['Song','Words','Complete groups','Complete syllables','Partial groups',
                  'Partial syllables','Accepted internal edges','Whole-word fallback'],[
              [k,v['words'],v['completeSoundGroups'],v['completeSyllables'],v['partialSoundGroups'],
               v['partialSyllables'],v['supportedInternalLandmarks'],v['whole-word']]
              for k,v in [*coverage.items(),('All',adaptive['totals'])]])]
    print('\n\n'.join(sections))


if __name__=='__main__':
    main(Path(sys.argv[1]))
