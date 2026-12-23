"""Compose existing state, attack and release evidence on the original sample grid."""
from collections import defaultdict
import numpy as np
from scipy.ndimage import maximum_filter1d, minimum_filter1d, uniform_filter1d
from scipy.signal import find_peaks
from sklearn.linear_model import LogisticRegression
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
from states import shift

MIN_MS = 18
WINDOW_MS = 45
ADDITION_THRESHOLDS = (.30, .40, .50, .60, .70, .80)


class Evidence:
    def __init__(self, row, trace, learned, base, regions, novelty):
        self.rate = row['sr']
        self.frames = row['frames']
        self.t = row['t']
        self.x = row['x']
        self.p = row['p']
        self.state = trace['state']
        self.coherence = trace['coherence']
        self.learned = learned
        self.novelty = novelty
        self.base = dict.fromkeys(map(tuple, base))
        self.regions = list(map(tuple, regions))
        self.features, self.restart = self.measure()

    def frame(self, a):
        return min(len(self.t) - 1, int(np.searchsorted(self.t, a)))

    def measure(self):
        x, p = self.x, self.p
        level = x[:, 0]
        mel = x[:, 40:60] - x[:, 30:31]
        before = shift(uniform_filter1d(level, 5), -6)
        after = shift(uniform_filter1d(level, 5), 6)
        middle = minimum_filter1d(level, 7)
        dip = np.minimum(before, after) - middle
        displacement = np.std(shift(mel, 5) - shift(mel, -5), axis=1)
        voicing = x[:, -4]
        pitch_seen = shift(voicing, -8) * shift(voicing, 8)
        f0 = x[:, -3].clip(.11)
        pitch_step = 12 * abs(np.log2(shift(f0, 8) / shift(f0, -8))) * pitch_seen
        attack = np.maximum(0, after - middle)
        release = np.maximum(0, before - middle)
        learned_on, learned_off = (self.proximity(positions) for positions in self.learned)
        onset, offset = (self.proximity(positions) for positions in self.novelty)
        features = np.column_stack([self.state, self.coherence, level, before, after,
            dip, displacement, attack, release, p[:, :5], x[:, 2:6], voicing,
            shift(voicing, 6) - shift(voicing, -6), pitch_seen, pitch_step,
            learned_on, learned_off, onset, offset])
        # Every route needs a broadband or interruption cue in addition to an attack.
        interruption = (dip >= 7) & (attack >= 8)
        broadband = ((displacement >= 6) & (attack >= 6) & (x[:, 2] >= 2.5)) | (
            (p[:, 4] >= .66) & (attack >= 7))
        corroborated = (learned_on >= .35) | (p[:, 0] >= .36) | (self.state >= .32)
        restart = np.where((interruption | broadband) & corroborated,
            .35 * self.state + .35 * p[:, 0] + .30 * np.clip(attack / 18, 0, 1), 0)
        return features, restart

    def proximity(self, positions):
        if not len(positions):
            return np.zeros(len(self.t))
        distance = np.abs(self.t[:, None] - np.array(positions)[None, :]).min(1)
        return np.maximum(0, 1 - distance / (.020 * self.rate))

    def seeds(self, adaptive):
        if not adaptive:
            return self.regions, []
        peaks = find_peaks(self.restart, height=.28, distance=max(1, .024 * self.rate /
                                                                  (self.t[1] - self.t[0])))[0]
        derived, restarts = [], []
        flanks = ([(0, self.regions[0][0]), (self.regions[-1][1], self.frames)]
                  if self.regions else [(0, self.frames)])
        for a, b in self.regions + flanks:
            anchors = [a, b]
            for i in sorted(peaks, key=lambda ix: -self.restart[ix]):
                sample = int(self.t[i])
                if a < sample < b and min(abs(sample - q) for q in anchors) >= .024 * self.rate:
                    anchors.append(sample)
                    restarts.append(sample)
            if len(anchors) > 2:
                anchors.sort()
                # Clip flanks are open. Only observed restart/transition pairs can close a span.
                if a == 0:
                    anchors.pop(0)
                if b == self.frames:
                    anchors.pop()
                derived.extend(zip(anchors, anchors[1:]))

        return self.regions + derived, sorted(restarts)


def fit_score(x, y):
    return make_pipeline(StandardScaler(), LogisticRegression(C=.25, max_iter=500)).fit(x, y)


def train_ends(clips):
    matrices = [[], []]
    labels = [[], []]
    for evidence, row in clips:
        t = evidence.t
        sr = evidence.rate
        eligible = row['events']
        known = row['mask']
        for axis, key in enumerate(('start', 'end')):
            refs = [(e[key], e) for e in eligible if not e['uncertain']
                    and .025 * sr < e[key] < 2.375 * sr]
            if not refs:
                continue
            distance = abs(t[:, None] - np.array([a for a, _ in refs])).min(1) / sr
            keep = ((distance <= .012) | (known & (distance > .018))) & (np.arange(len(t)) % 2 == 0)
            keep &= (t > .025 * sr) & (t < 2.375 * sr)
            matrices[axis].append(evidence.features[keep])
            labels[axis].append(distance[keep] <= .012)
    return [fit_score(np.concatenate(x), np.concatenate(y)) for x, y in zip(matrices, labels)]


def edge_curves(e, models):
    return np.column_stack([m.predict_proba(e.features)[:, 1] for m in models])


def candidates(e, curves, adaptive=True):
    """Retain the original span and independent, locally re-owned variants."""
    pool = defaultdict(set)
    spans, restart = e.seeds(adaptive)
    min_length = MIN_MS * e.rate / 1000

    def best(s, axis):
        lo, hi = e.t.searchsorted([s - WINDOW_MS * e.rate / 1000,
                                    s + WINDOW_MS * e.rate / 1000])
        ix = np.arange(lo, hi)
        ix = ix[(e.t[ix] >= .025 * e.rate) & (e.t[ix] <= e.frames - .025 * e.rate)]
        if not len(ix):
            return s
        utility = curves[ix, axis] - .15 * abs(e.t[ix] - s) / (.045 * e.rate)
        return int(e.t[ix[utility.argmax()]])

    for span in e.base:
        pool[span].add('protected')
    owned = []
    for a, b in spans:
        base_source = 'state' if (a, b) in e.regions else 'restart'
        pool[a, b].add(base_source)
        left, right = best(a, 0), best(b, 1)
        for start, end in [(left, b), (a, right), (left, right)]:
            if end - start >= min_length and (start, end) != (a, b):
                pool[start, end].add('owned-' + base_source)
        if base_source == 'state':
            owned.append((left, right) if right - left >= min_length else (a, b))
    return dict(pool), owned, restart


def overlap(a, b):
    return max(0, min(a[1], b[1]) - max(a[0], b[0]))


def iou(a, b):
    return overlap(a, b) / (max(a[1], b[1]) - min(a[0], b[0]))


def conflicts(a, b, rate):
    """Distinct occurrences can overlap briefly. Competing spans share substantial time."""
    common = overlap(a, b)
    return (iou(a, b) >= .42 or (common > .030 * rate and
                  common >= .72 * min(a[1] - a[0], b[1] - b[0])))


def interval_features(e, span, sources, curves):
    a, b = span
    i, j = e.frame(a), e.frame(b)
    middle = slice(i, max(i + 1, j))
    other = [p for p in e.base if p != span]
    nearby = sorted(other, key=lambda q: abs(q[0] - a))[:4]
    preceding = max((q[1] for q in nearby if q[0] < a), default=a)
    following = min((q[0] for q in nearby if q[0] > a), default=b)
    return np.r_[curves[i, 0], curves[j, 1], e.state[i], e.state[j],
        e.coherence[middle].mean(0), e.x[middle, 0].mean(), e.p[i, 0], e.p[j, 1],
        e.restart[i], e.restart[j], np.log1p(1000 * (b - a) / e.rate),
        np.clip((a - preceding) / e.rate, -.3, .3),
        np.clip((following - b) / e.rate, -.3, .3),
        max([iou(span, p) for p in nearby] + [0.]),
        [name in sources for name in ('protected', 'state', 'restart', 'owned-state', 'owned-restart')]]


def selector(e, ranked, baseline, margin, threshold, treatment):
    """Fixed budget refinements affect at most one protected interval per decision."""
    selected = list(baseline)
    edits = []
    if treatment == 'add':
        for q, score in ranked.items():
            if score >= threshold and not any(conflicts(q, p, e.rate) for p in selected):
                selected.append(q)
        return selected, edits
    blocked = set()
    for q, score in ranked.items():
        if score < threshold or q in e.base or q in selected:
            continue
        conflicting = [p for p in selected if conflicts(q, p, e.rate)]
        if len(conflicting) != 1:
            continue
        old = conflicting[0]
        if old in blocked or old not in baseline or score < ranked[old] + margin:
            continue
        # Both endpoints stay local to the same candidate. Leave its neighbours untouched.
        if max(abs(x - y) for x, y in zip(q, old)) > .055 * e.rate:
            continue
        neighbours = sorted([p for p in baseline if p != old], key=lambda p: abs(p[0] - old[0]))
        if margin >= .12 and any(overlap(q, p) - overlap(old, p) > .010 * e.rate
                                   for p in neighbours):
            continue
        selected[selected.index(old)] = q
        edits.append(dict(old=old, new=q, oldScore=ranked[old], newScore=score))
        blocked.update([old, q])
        if margin >= .12:
            ordered = sorted(baseline)
            i = ordered.index(old)
            blocked.update(ordered[max(0, i - 1):i + 2])
    return selected, edits
