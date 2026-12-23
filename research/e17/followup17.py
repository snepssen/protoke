"""Exploratory paired budgets and contextual linkage of frozen transcripts."""
from bisect import bisect_right
from pathlib import Path
import sys
import numpy as np
from sound_decode import words
from lexical import split_token
from sound_inputs import W, read, save
from experiment import E16


def sequence(candidates, quota, rate):
    """Cardinality-constrained weighted interval scheduling."""
    if not quota:
        return []
    ordered = sorted(candidates, key=lambda u: (u['end'], u['start']))
    ends = [u['end'] for u in ordered]
    compatibility = [bisect_right(ends, u['start'] + .012 * rate, hi=i)
                     for i, u in enumerate(ordered)]
    values = np.full((len(ordered) + 1, quota + 1), -np.inf)
    values[:, 0] = 0
    chosen = np.zeros_like(values, dtype=bool)
    for i, (u, previous) in enumerate(zip(ordered, compatibility), 1):
        values[i] = values[i - 1]
        offer = values[previous, :-1] + u['score'] + .10 * u['protected']
        take = offer > values[i, 1:]
        values[i, 1:][take] = offer[take]
        chosen[i, 1:] = take
    if not np.isfinite(values[-1, -1]):
        return None
    result = []
    i, n = len(ordered), quota
    while n:
        if chosen[i, n]:
            u = ordered[i - 1]
            result.append((u['start'], u['end']))
            i = compatibility[i - 1]
            n -= 1
        else:
            i -= 1
    return result[::-1]


def main(out):
    by_clip = read(out / 'candidates.json')['clips']
    selected = read(out / 'selected.json')['clips']
    previous_paths = read(E16 / 'paths.json')
    paths = read(out / 'paths.json')
    fallback = {}
    for budget, name in [(323, 'E15strict'), (349, 'E15add')]:
        tag = f'sequence{budget}'
        paths[tag] = {}
        fallback[tag] = []
        for k, row in by_clip.items():
            previous = previous_paths[name][k]
            path = sequence(row['candidates'], len(previous), row['rate'])
            if path is None:
                fallback[tag].append(k)
                path = previous
            paths[tag][k] = path
    save(out / 'paths.json', paths)
    save(out / 'sequence.json', dict(fallback=fallback))
    prior = read(E16 / 'language.json')
    lexical = {}
    for k, row in by_clip.items():
        sheet = words(' '.join(read(W / (row['recording'] + '.json'))))
        candidates = row['candidates']
        units = selected[k]['occurrences']
        lexical[k] = []
        for token in prior['clips'][k]['words']:
            old = token['options']
            resolved = split_token(token, sheet, units, row['rate'])
            all_options = split_token(token, sheet, candidates, row['rate']) if old or resolved else []
            if old or resolved or token['possibleFragment'] or token['possibleRepeat']:
                lexical[k].append(dict(raw=token['word'], emissionMs=[token['start'], token['end']],
                    previous=old, resolved=resolved, alternatives=all_options,
                    possibleRepeat=token['possibleRepeat'], possibleFragment=token['possibleFragment']))
    assert any(v['raw'] == 'sentenceas' and any(a['tokens'] == ['sentence', 'has']
                   for a in v['previous']) for v in lexical['T02'])
    save(out / 'language.json', dict(prior='e16/language.json', supportOnly=lexical))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
