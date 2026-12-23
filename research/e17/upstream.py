"""Generate outer-safe training evidence from frozen observations."""
from itertools import combinations
from pathlib import Path
import sys
import numpy as np
from sound_inputs import R, W, read, save
from sound_learn import edge_data, frame_features, train, detect_new, link
from repair import ReleaseClip, model_fit, freeze_pool, apply
from states import load_rows, fit, infer, cuts, decode

E16 = R / 'runs/e16'


def paths(branch):
    return [[u['start'], u['end']] for u in branch]


def main(out):
    rows = load_rows()
    songs = sorted({r['song'] for r in rows.values()})
    old = read(W / 'acoustic.json')
    clips = {k: ReleaseClip(W / f'{k}.npz') for k in rows}
    learned = {}
    for k, row in rows.items():
        v = dict(clips[k].data)
        with np.load(W / f'{k}.npz') as raw:
            v['c'] = raw['c']
        ix, y = edge_data(row, row['events'])
        learned[k] = dict(f=frame_features(v), ix=ix, y=y)
    for i, j in combinations(range(len(songs)), 2):
        folder = out / f'{i}-{j}'
        folder.mkdir()
        target = {songs[i], songs[j]}
        training = [k for k, r in rows.items() if r['song'] not in target]
        detector = train([learned[k] for k in training])[1]
        repair = model_fit([(clips[k], old[k]['edges'], rows[k]['events']) for k in training])
        state = fit([rows[k] for k in training], False)
        metadata = {}
        for k, row in rows.items():
            if row['song'] not in target:
                continue
            on, off = detect_new(detector, learned[k]['f'][1], row)
            coherence, score = infer(row, state, False)
            idx = cuts(row, score, 68)
            region = decode(row, score, idx[score[idx] >= .32])
            greedy, _, options, _, _ = freeze_pool(clips[k], repair, on, off,
                old[k]['edges']['spectral'][1], list(link((on, off), row['sr'])), [])
            base, _ = apply(on, greedy, options, edit_existing=False, keep_budget=False)
            metadata[k] = dict(learned=[on, off], base=paths(base), region=region['pairs'])
            np.savez_compressed(folder / f'{k}.npz', state=score, coherence=coherence)
        save(folder / 'manifest.json', dict(modelTrain=[s for s in songs if s not in target],
                                            observations=metadata))
        print('Nested evidence', i, j, flush=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
