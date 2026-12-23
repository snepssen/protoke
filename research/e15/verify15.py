"""Verify the frozen baseline comparison, local repair invariants and T02 regression."""
from pathlib import Path
import sys
from verify import compare
from sound_inputs import read, require
from repair import guard


def check(out, strict=False):
    data=read(out/'candidate-layer.json')
    name='acoustic-layer-strict.json' if strict else 'acoustic-layer.json'
    acoustic=read(out/name)['clips']
    probe=read(out/'donor-probe.json')['clips']
    benchmark=read(out/'benchmark.json')
    require(len(data)==63 and len(acoustic)==63,'63 clips')
    require(benchmark['E13']['hits']==149 and benchmark['E14original']['hits']==156,'baseline hits')
    require(benchmark['E14native']['count']==benchmark['E15open']['count']==323,'budget')
    require(benchmark['E15open']['lostNeighbours']==0,'neighbour retention')
    for name,row in data.items():
        attacks=[u['start'] for u in row['attacks']]
        base={u['start']:u['end'] for u in row['branches']['E13']}
        units=acoustic[name]['occurrences']
        assert len({u['id'] for u in units})==len(units)
        full={u['start']:u['end'] for u in units if u['end'] is not None}
        assert len(full)==len(base) and len(set(full.values()))==len(base)
        changes=probe[name]['changes'] if strict else row['openOnlyChanges']
        changed={u['current']['start'] for u in changes}
        for a,b in full.items():
            assert a<b
            if a in base:
                assert b==base[a]
        for a in changed:
            i=attacks.index(a)
            neighbours=attacks[max(0,i-1):i]+attacks[i+1:i+2]
            assert all(base.get(n)==full.get(n) for n in neighbours)
        assert all(u['masterStart']==u['start']+row['masterOffset'] and
                   (u['masterEnd'] is None if u['end'] is None else
                    u['masterEnd']==u['end']+row['masterOffset']) for u in units)
    case=read(out/'regressions.json')['T02']
    # Post-inference checks. No labelled case enters fitting or candidate selection.
    for e in case['events']:
        if e['id'] in (9,10,11):
            assert e['matches']['E15open']==e['matches']['E13']
            if strict:
                assert probe['T02']['methods']['donorProbe']['matched'][str(e['id'])]==e['matches']['E13']
    be=next(e for e in case['events'] if e['id']==11)
    assert be['matches']['E14native'] is None and be['matches']['E15open']['end']==66360
    assert not guard(66360,69600,69120,48000)
    print('63 clip budgets, unique releases, unchanged neighbours, master mapping and T02 verified')


if __name__=='__main__':
    main,replay=map(Path,sys.argv[1:])
    for name in ('benchmark.json','interval-comparison.json','candidate-layer.json','regressions.json',
                 'reference-assisted.json','donor-probe.json','acoustic-layer.json','acoustic-layer-strict.json'):
        compare(read(main/name),read(replay/name),name)
        print(name+' reproduced')
    assert (main/'Clips.md').read_bytes()==(replay/'Clips.md').read_bytes()
    for strict in (False,True):
        check(main,strict)
        check(replay,strict)
