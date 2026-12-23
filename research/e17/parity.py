"""Swift parity from cached E9 features via the Python E16 feature adapter."""
from pathlib import Path
import resource
import subprocess
import sys
import time
import numpy as np
import torch
from sound_inputs import R, read, save
from experiment import E16
from states import Network, infer, load_rows, make_row, cuts


def main(out):
    root = out / 'parity'
    root.mkdir()
    rows = load_rows()
    settings = read(E16 / 'folds.json')
    songs = sorted(settings)
    models, python = {}, {}
    for i, song in enumerate(songs):
        values, mean, scale = torch.load(E16 / f'fold{i}.pt', weights_only=True)[0]
        network = Network(len(mean))
        network.load_state_dict(values)
        python[song] = (network.eval(), mean.numpy(), scale.numpy())
        layers = []
        for j, layer in enumerate(network.layers):
            if isinstance(layer, torch.nn.Conv1d):
                layers.append(dict(inputs=layer.in_channels, outputs=layer.out_channels,
                    kernel=layer.kernel_size[0], dilation=layer.dilation[0],
                    weights=values[f'layers.{j}.weight'].numpy().ravel(),
                    bias=values[f'layers.{j}.bias'].numpy()))
        models[song] = dict(mean=mean.numpy(), scale=scale.numpy(), layers=layers)
    with np.load(R / 'runs/e10/chant.npz') as data:
        rows['chant'] = make_row(dict(song=songs[0], t=data['t'], x=data['x'], p=data['p'],
                                      sr=48000, frames=len(data['y']), offset=289 * 48000, lane='lead'))
    save(root / 'manifest.json', dict(models=models,
        fixtures=[dict(id=k, fold=r['song']) for k, r in rows.items()]))
    for k, row in rows.items():
        row['features'].astype('<f4').tofile(root / f'{k}.f32')
    executable = root / 'state-parity'
    subprocess.run(['swiftc', '-O', 'StateParity.swift', '-o', executable], check=True)
    performance = {}
    for block in (0, 127):
        mark = time.perf_counter()
        proc = subprocess.run(['/usr/bin/time', '-l', executable, root, str(block)],
                              check=True, text=True, capture_output=True)
        peak = int(next(line.split()[0] for line in proc.stderr.splitlines()
                        if 'maximum resident set size' in line))
        performance[block] = dict(seconds=time.perf_counter() - mark, peakRSSBytes=peak)
    checks = {}
    for k, row in rows.items():
        c, s = infer(row, python[row['song']], False)
        if k != 'chant':
            with np.load(E16 / f'{k}.npz') as original:
                np.testing.assert_array_equal(original['samples'], row['t'])
                np.testing.assert_array_equal(original['coherence'], c)
                np.testing.assert_array_equal(original['state'], s)
        expected = np.c_[c, s]
        full, chunked = [np.fromfile(root / f'{k}.swift-{b}.f32', '<f4').reshape(-1, 6)
                         for b in (0, 127)]
        error = abs(expected - full).max(0)
        np.testing.assert_allclose(full, expected, atol=3e-6, rtol=0)
        np.testing.assert_array_equal(full, chunked)
        spacing, threshold = settings[row['song']]['settings']['state']
        def peaks(score):
            i = cuts(row, score, spacing)
            return row['t'][i[score[i] >= threshold]]
        samples = peaks(s)
        np.testing.assert_array_equal(samples, peaks(full[:, -1]))
        checks[k] = dict(rate=row['sr'], lane=row['lane'], frames=row['frames'], offset=row['offset'],
                         untrackedF0Frames=int((row['x'][:, -3] <= 0).sum()),
                         maxError=error, transitionSamples=samples,
                         masterTransitions=samples + row['offset'])
    save(out / 'parity.json', dict(clips=checks, contextFrames=70, chunkFrames=127,
                                  performance=performance))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
