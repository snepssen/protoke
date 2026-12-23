"""Render the frozen aggregate metrics as a compact reference appendix."""
from pathlib import Path
import sys
from sound_inputs import read


def pretty(v):
    if v is None:
        return '–'
    if isinstance(v, float):
        return f'{v:.3f}'
    return str(v)


def table(header, rows):
    return '\n'.join(['| ' + ' | '.join(header) + ' |',
                     '| ' + ' | '.join('---' for _ in header) + ' |',
                     *['| ' + ' | '.join(map(pretty, row)) + ' |' for row in rows]])


def main(out):
    b = read(out / 'benchmark.json')
    methods = b['methods']
    compare = read(out / 'retention.json')
    sections = ['# Frozen E17 results',
        'Boundary rows use the endpoints of complete proposals for every method. '
        'See benchmark.json for E16 scores that include open edges and for all tolerance detail.']
    sections.extend(['## Complete intervals',
        table(['Method', 'Proposals', '10 ms', '20 ms', '30 ms', '50 ms', '100 ms', 'Precision',
               'Recall', 'Short ≤80 ms', 'Contacts', 'Overlaps', 'Merge', 'Split'],
              [[m, s['n'], *s['hitsByTolerance'].values(), s['precision'], s['recall'],
                s['short']['hits'], s.get('contactHit', 0), s.get('overlapHit', 0),
                s['merge'], s['split']] for m, s in methods.items()])])
    for axis in ('start', 'end'):
        sections.extend([f'## {axis.title()} timing',
            table(['Method', 'P30', 'R30', 'F1 10', 'F1 20', 'F1 30', 'F1 50', 'F1 100',
                   'Strict F1 30', 'Median ms', 'P90 ms', 'P95 ms', 'Missing'],
                  [[m, d['30'][axis]['precision'], d['30'][axis]['recall'],
                    *[x[axis]['f1'] for x in d.values()],
                    *[d['30'][axis][key] for key in ('strictF1', 'medianAbsMs', 'p90', 'p95', 'missed')]]
                   for m, d in ((m, s['edgesFromCompleteSpans']) for m, s in methods.items())])])
    sections.extend(['## Joint family and boundary accuracy',
        'Each method has 131 eligible family references with two observed endpoints. '
        'Coverage includes only matched spans with a non-abstained prediction.',
        table(['Method', 'Forced correct', 'Selective correct', 'Abstentions', 'Missing', 'Coverage'],
              [[m, d['forced']['correct'], *[d['selective'][k] for k in ('correct', 'unknown',
                 'missing', 'coverage')]] for m, d in b['jointFamily'].items()])])
    for tag in ('E15strict', 'E15add'):
        sections.extend([f'## Preservation against {tag}',
            table(['Method', 'Preserved', 'Lost', 'Gained', 'Baseline spans removed', 'Lost neighbour'],
                  [[m, *[d[tag]['total'].get(k, 0) for k in ('preserved', 'lost', 'gained',
                      'removedSpans', 'lostAdjacent')]] for m, d in compare.items()])])
    focus = ('independent', 'protected50', 'refine323m20', 'refine349m20', 'sequence323', 'sequence349')
    for tag in focus:
        base = 'E15strict' if '323' in tag else 'E15add'
        sections.extend([f'## {tag} by recording',
            table(['Recording', 'Correct', 'Proposals', 'Preserved', 'Lost', 'Gained', 'Lost neighbour'],
                  [[recording, methods[tag]['bySong'][recording]['hits'],
                    methods[tag]['bySong'][recording]['n'], *[s[k] for k in
                    ('preserved', 'lost', 'gained', 'lostAdjacent')]]
                   for recording, s in compare[tag][base]['byRecording'].items()])])
    print('\n\n'.join(sections))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
