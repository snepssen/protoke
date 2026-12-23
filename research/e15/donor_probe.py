"""Restrict count-preserving swaps to donors with a corroborated internal attack."""
from pathlib import Path
import sys
from sound_inputs import W, read, save, require
from repair import apply
from experiment import metrics, delta, summary


def interrupted(donor,edges,rate):
    margin=.030*rate
    tolerance=.018*rate
    candidates=edges['direct'][0]
    corroboration=edges['spectral'][0]+edges['adaptive'][0]
    return any(donor['start']+margin<=a<=donor['end']-margin and
               any(abs(a-b)<=tolerance for b in corroboration) for a in candidates)


def main(out):
    e13=read(W/'acoustic.json')
    layer=read(out/'candidate-layer.json')
    audit=read(out/'interval-comparison.json')
    result={}
    for name,row in layer.items():
        edges=e13[name]['edges']
        attacks=edges['learned'][0]
        base=row['branches']['E13']
        allowed={u['start'] for u in base if interrupted(u,edges,row['rate'])}
        proposals,changes=apply(attacks,base,{int(a):p for a,p in row['alternatives'].items()},
                                edit_existing=False,donor_starts=allowed)
        require(len(proposals)==len(base),name+' donor probe budget')
        r=audit[name]
        stat=metrics(proposals,r['reference'],r['rate'])
        # The frozen audit has JSON object keys as strings. Match IDs are integers.
        baseline=dict(r['methods']['E13'])
        baseline['matched']={int(i):s for i,s in baseline['matched'].items()}
        stat['delta']=delta(baseline,stat,changes,attacks,r['rate'])
        result[name]=dict(song=r['song'],methods={'donorProbe':stat},changes=changes,
                          proposals=proposals,eligibleDonors=sorted(allowed))
    save(out/'donor-probe.json',dict(summary=summary(result,{} )['donorProbe'],clips=result))


if __name__=='__main__':
    main(Path(sys.argv[1]))
