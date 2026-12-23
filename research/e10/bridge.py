"""Post-hoc MPUR case study. Score only the two previously inspected occurrences.

Treat the word opening and coda as explicit uncertainties. Do not rank
candidates using annotation distances. Never pool with the held-out results.
"""

import numpy as np
from recovery import refs
from continuity import inputs, measure, direct, save


def bridge(t, x, p, sr, a, b):
    # The first stop release and the onset of a later vowel are less
    # ambiguous than the sonorant between them. Inspect both directions.
    time = t / sr
    energy = x[:, 0]
    change = x[:, 35]
    edge = p[:, :2].max(1)

    def snap(lo, hi, objective):
        ix = np.flatnonzero((time >= lo) & (time <= hi))
        return int(ix[np.argmax(objective[ix])])

    rise = energy - np.roll(energy, 8)
    release = snap(a + 0.025, a + 0.42 * (b - a), p[:, 0] + 0.012 * rise)
    # Backward from the known right edge. Admit short codas that peak
    # inside the primary lattice exclusion zone.
    coda = snap(b - 0.12, b - 0.012, edge + 0.035 * change)
    vowel = snap(time[release] + 0.085, time[coda] - 0.05, edge + 0.035 * change)
    # Length-weighted interpolation ONLY between anchored sounds. Constrain
    # search to the original 22 ms envelope and the original detector.
    proposal = time[release] + (time[vowel] - time[release]) * 0.17 / (0.17 + 0.095)
    internal = snap(
        proposal - 0.035, proposal + 0.035, edge + 0.055 * change - 4 * abs(time - proposal)
    )
    indices = [release, internal, vowel, coda]
    return dict(
        proposal=proposal,
        estimated=[a, *time[indices], b],
        support=edge[indices],
        inferred=[False, True, False, True],
    )


def main():
    rows = []
    for c in inputs("test"):
        if not c.name.startswith("MPUR/sing"):
            continue
        for word, seq in refs(c):
            if word != "p|u|l|i|ng":
                continue
            t, x, _ = measure(c.x, c.sr)
            result = bridge(t, x, direct(x), c.sr, seq[0][0], seq[-1][1])
            err = np.array(result["estimated"]) - np.array([seq[0][0]] + [r[1] for r in seq])
            rows.append(
                dict(
                    clip=c.name,
                    **result,
                    errorMs=err * 1000,
                    within30=np.maximum(abs(err[:-1]), abs(err[1:])) <= 0.03,
                )
            )
    save("bridge.json", rows)


if __name__ == "__main__":
    main()
