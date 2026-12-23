"""Regression and replay checks for the research artifacts."""
from pathlib import Path
import sys
import numpy as np
from sound_inputs import ORIGINAL, read, digest
from experiment import E16


def verify(out, native):
    c = read(out / 'candidates.json')['clips']
    selected = read(out / 'selected.json')['clips']
    base = read(E16 / 'paths.json')
    paths = read(out / 'paths.json')
    assert len(c) == len(selected) == 63
    for original in read(ORIGINAL / 'master.json'):
        k = original['clip']
        v = c[k]
        assert v['masterOffset'] == original['offset'] and v['rate'] == original['rate']
        table = {u['id']: (u['start'], u['end']) for u in v['candidates']}
        assert len(table) == len(set(table.values()))
        assert all(0 <= a < b <= v['frames'] for a, b in table.values())
        protected = [(u['start'], u['end']) for u in v['candidates'] if u['protected']]
        assert set(protected) == set(map(tuple, base['E15add'][k]))
        assert set(map(tuple, base['stateAdd'][k])) <= set(table.values())
        assert set(protected) <= set(map(tuple, paths['protected50'][k]))
        assert paths['protected50'][k] == [[u['start'], u['end']]
            for i in v['paths']['protected50'] for u in [v['candidates'][i - 1]]]
        assert {u['id'] for u in selected[k]['occurrences']} == set(v['paths']['protected50'])
        for q in (323, 349):
            baseline = base['E15strict' if q == 323 else 'E15add']
            assert all(len(p[k]) == len(baseline[k]) for name, p in paths.items()
                       if name.startswith((f'refine{q}', f'sequence{q}')))
        with np.load(out / 'ownership' / f'{k}.npz') as data, np.load(E16 / f'{k}.npz') as prior:
            np.testing.assert_array_equal(data['samples'], prior['samples'])
    t02 = {(u['start'], u['end']) for u in c['T02']['candidates']}
    assert {(62760, 66360), (62400, 69120)} <= t02
    assert [62760, 66360] in paths['protected50']['T02']
    assert read(out / 'benchmark.json')['methods']['protected50']['ref'] == 459
    assert len(read(out / 'controls.json')['fixtures']) == 58
    if native:
        parity = read(out / 'parity.json')
        assert len(parity['clips']) == 64
        assert parity['clips']['T15']['rate'] == 44100 and parity['clips']['T51']['lane'] == 'backing'
    print('Verified 63 clocks, exact per-clip budgets, immutable candidates and T02 regression', flush=True)


def compare(a, b):
    for name in ('models', 'paths', 'edits', 'candidates', 'selected', 'benchmark',
                 'retention', 'matches', 'regressions', 'language', 'controls', 'overlaps', 'sequence'):
        filename = f'{name}.json'
        assert digest(a / filename) == digest(b / filename), filename
    for left in (a / 'ownership').glob('*.npz'):
        with np.load(left) as x, np.load(b / 'ownership' / left.name) as y:
            for field in x.files:
                np.testing.assert_array_equal(x[field], y[field])
    x, y = a / 'parity.json', b / 'parity.json'
    if x.exists() and y.exists():
        assert read(x)['clips'] == read(y)['clips']
    print('Reproduced candidate paths, controls, ownership traces and native parity observations')


if __name__ == '__main__':
    first = Path(sys.argv[1])
    verify(first, (first / 'parity.json').exists())
    if len(sys.argv) > 2:
        second = Path(sys.argv[2])
        verify(second, (second / 'parity.json').exists())
        compare(first, second)
