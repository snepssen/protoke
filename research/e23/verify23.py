"""Consolidate and verify the E23 pilot evidence without changing earlier runs."""
from collections import Counter
import json
from pathlib import Path
import shutil
import subprocess
import sys
from sound_inputs import R, digest, read, save

ROOT=Path(__file__).resolve().parents[2]


def inventory(out):
    configs={name:read(ROOT/f'research/{name}/config.json') for name in ('e9','e10')}
    earlier={name:{k:v for k,v in c.items() if k in ('train','dev','test','newTrain','newDev','hold')}
             for name,c in configs.items()}
    known={q for c in earlier.values() for group in c.values() for q in group}
    labelled=[]
    for epoch in ('e9','e10'):
        folder=R/'runs'/epoch/'input'
        for p in sorted(folder.glob('*/*/*.txt')):
            id=str(p.relative_to(folder).with_suffix(''))
            labelled.append(dict(stage=epoch,id=id,earlierPartition=id in known,
                referenceSha256=digest(p),audioSha256=digest(p.with_suffix('.wav'))))
    assert labelled and all(q['earlierPartition'] for q in labelled)
    save(out/'prospective-inventory.json',dict(earlierPartitions=earlier,independentLocal=labelled,
           prospectiveEligible=0,qualification='The available independent NUS recordings were used in earlier experiments. '
                'User song annotations and known digital fixtures remain separate. No fresh independent accuracy estimate.'))


def verify(out):
    e22=R/'runs/e22'
    prior=read(e22/'benchmark.json')['timing']['predicted']
    parity=read(out/'parity.json')['vectors']
    for case in parity:
        assert case['pcm']['max']<=2e-6 and case['outOfPowerTolerance']==0
        assert case['chunkFeatures']['max']==0 and case['chunkCoordinates']
        assert case['e9']['p999']<.01 and case['e10']['p999']<.01
        assert not case['onsetRelease']['added'] and not case['onsetRelease']['removed']
    matched=sum(p['onsetRelease']['matched'] for p in parity)
    failed_shape=[p['case'] for p in parity if p['dbShape']['p999']>.15 or p['dbShape']['max']>.5]
    assert matched==93 and failed_shape
    songs=read(out/'full-song.json')
    assert len(songs)==8 and all(s['unassignedNativeObservations']==sum(s['events'].values()) for s in songs.values())
    strict=read(out/'strict-projection.json')['clips']
    coverage=Counter()
    for c in strict.values():
        coverage.update(c['coverage'])
    assert [coverage[k] for k in ('sourceWords','wordsWithLandmarks','acceptedLandmarks')]==[1616,817,1429]
    studio=read(out/'studio-benchmark.json')
    assert studio['reopen']['timelineIdentical'] and studio['optIn']['timelineIdentical']
    assert studio['optIn']['observations']>0 and studio['display']['adaptive']>studio['display']['syllable']
    media=Path(studio['studioExport']['results'][0])
    assert media.is_file()
    ffprobe=shutil.which('ffprobe')
    def video_clocks(path):
        datum=json.loads(subprocess.check_output([ffprobe,'-v','error','-select_streams','v:0',
            '-show_frames','-show_entries','frame=best_effort_timestamp_time','-of','json',path]))
        return [float(f['best_effort_timestamp_time']) for f in datum['frames']]
    frames={}
    for fps,x in studio['render'].items():
        rate=int(fps)
        pts=video_clocks(out/x['file'])
        assert len(pts)==x['expectedFrameCount']==x['displayedFrameCount']
        assert all(abs(q-i/rate)<2e-6 for i,q in enumerate(pts))
        frames[fps]=dict(ptsCount=len(pts),firstPts=pts[0],lastPts=pts[-1],constantRate=True)
    stats=read(out/'native-regression.json')
    assert stats['cancellation']['noCommittedResult'] and stats['cancellation']['sameEvidence']
    # Preserve all externally measured evidence without describing the transferred result as new accuracy.
    summary=dict(schema='protoke.e23.benchmark/1',
      scope='Native E9/E10 signal and model path plus a protected E22 compatibility projection in Mac Studio.',
      E22FrozenPredicted=prior,E23FreshInternalTiming=None,preservedProjection=coverage,
      parity=dict(caseCount=len(parity),exactDirectRoleCandidates=matched,shapeToleranceFailures=failed_shape,
                  perCase=parity),songs=songs,sourceWorkflows=read(out/'source-workflows.json'),
      studio=studio,framePTS=frames,nativeRegression=stats,
      prospective=read(out/'prospective-inventory.json')['prospectiveEligible'])
    if (out/'memory-summary.json').is_file():
        summary['memory']=read(out/'memory-summary.json')
    save(out/'benchmark.json',summary)

    used=[e22/'results.sha256',e22/'benchmark.json',e22/'song-diagnostics.json',
          R/'runs/e20/adaptive.json',R/'runs/e19/hierarchy.json',R/'corpora/suno-sources.json',
          R/'benchmarks/2026-12-16-e9/direct.pt',R/'runs/e10/continuity.pt']
    for song in songs.values():
        used.append(Path(song['source']))
        if song['registeredStem']:
            used.append(Path(song['registeredStem']))
    used.extend(sorted((out/'vectors').glob('*.wav')))
    used.extend((out/'studio-fixture').glob('*.wav'))
    ledger={str(p):digest(p) for p in sorted(set(used))}
    save(out/'inputs.json',ledger)
    print(f'E23 verified: {matched} exact native role candidates, {len(songs)} full-length sources, shared 30/60-fps cues.')


if __name__=='__main__':
    out=Path(sys.argv[1])
    inventory(out)
    verify(out)
