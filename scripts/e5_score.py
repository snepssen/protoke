"""E5 scoring: globally optimal occurrence matching with explicit error categories.

Replaces E4's greedy nearest-onset matching for new results while keeping the
E4 mode available (``e4_reconcile.score``) for historical comparison.

Each reference occurrence ends in exactly one class:
  exact        same spelling (case and punctuation ignored only)
  normalised   same after normalisation (apostrophes, hyphens, digits as written)
  similar      different word that sounds alike (phonetic similarity from eSpeak IPA)
  displaced    a lexical match exists but more than ``near`` seconds away
  missing      nothing usable
Each unmatched hypothesis is a ``duplicate`` (lexical match of an already
matched reference overlapping it) or an ``insertion``.
A reference is ``ambiguous`` when two hypotheses compete for it at nearly
equal cost; it is still scored, and counted separately.

Matching is a single assignment (Hungarian) over the whole excerpt, so one
good match cannot be stolen by a nearer but worse candidate.
"""

import difflib
import functools
import subprocess

import numpy as np
from scipy.optimize import linear_sum_assignment

NEAR, FAR = 0.5, 3.0
BIG = 1e6


def norm(text):
    return "".join(c for c in text.lower() if c.isalnum() or c == "'").strip("'")


def plain(text):
    return "".join(c for c in text if c.isalnum() or c in "'-").strip("'-")


@functools.lru_cache(maxsize=None)
def ipa(word):
    if not word:
        return ""
    out = subprocess.run(["espeak-ng", "-q", "--ipa", "-v", "en-us", word],
                         capture_output=True, text=True).stdout
    return "".join(c for c in out if c.isalpha() or c in "ɪʊəɛæɔɑʌɜɐθðʃʒŋɹɾʔ")


def lexical(h, r):
    """0 exact, 1 normalised, 2 sounds alike, None unrelated."""
    if plain(h).lower() == plain(r).lower() and plain(h):
        return 0
    a, b = norm(h), norm(r)
    if not a or not b:
        return None
    if a == b:
        return 1
    if difflib.SequenceMatcher(None, a, b).ratio() >= 0.75:
        return 1
    if difflib.SequenceMatcher(None, ipa(a), ipa(b)).ratio() >= 0.6:
        return 2
    return None


def overlap(a, b):
    return min(a["end"], b["end"]) - max(a["start"], b["start"])


def score(hyp, ref, tolerances=(0.05, 0.1, 0.2)):
    n, m = len(hyp), len(ref)
    cost = np.full((max(n, 1), max(m, 1)), BIG)
    lex = {}
    for i, h in enumerate(hyp):
        for j, r in enumerate(ref):
            d = abs(h["start"] - r["start"])
            if d > FAR:
                continue
            k = lexical(h["text"], r["text"])
            if k is None:
                continue
            if k == 2 and d > NEAR:
                continue  # a different word far away is not evidence of anything
            lex[i, j] = k
            cost[i, j] = d + 0.25 * k + (1.0 if d > NEAR else 0.0)
    rows, cols = linear_sum_assignment(cost) if n and m else ([], [])
    pairs = {(i, j) for i, j in zip(rows, cols) if cost[i, j] < BIG}
    href = {i: j for i, j in pairs}
    rmatch = {j: i for i, j in pairs}

    classes = {}
    for j, r in enumerate(ref):
        i = rmatch.get(j)
        if i is None:
            classes[j] = "missing"
        elif abs(hyp[i]["start"] - r["start"]) > NEAR:
            classes[j] = "displaced"
        else:
            classes[j] = ("exact", "normalised", "similar")[lex[i, j]]
    ambiguous = 0
    for j in range(m):
        c = sorted(cost[:, j][cost[:, j] < BIG]) if n else []
        if len(c) >= 2 and c[1] - c[0] < 0.05:
            ambiguous += 1
    dup = ins = 0
    for i, h in enumerate(hyp):
        if i in href:
            continue
        if any(lex.get((i, j), 9) < 2 and overlap(h, ref[j]) > 0 for j in rmatch):
            dup += 1
        else:
            ins += 1

    timed = [(hyp[i], ref[j]) for i, j in pairs if classes[j] in ("exact", "normalised", "similar")]
    on = np.array([h["start"] - r["start"] for h, r in timed])
    off = np.array([h["end"] - r["end"] for h, r in timed])
    out = {k: sum(1 for c in classes.values() if c == k)
           for k in ("exact", "normalised", "similar", "displaced", "missing")}
    out.update(ref=m, hyp=n, duplicate=dup, insertion=ins, ambiguous=ambiguous, on=on, off=off,
               classes=classes, pairs=pairs)
    lexical_ok = out["exact"] + out["normalised"]
    for t in tolerances:
        bad = sum(1 for a, b in zip(on, off) if abs(a) > t or abs(b) > t)
        # occurrence fixes: wrong word, displaced, missing, spurious; boundary fixes: timing beyond t
        out[f"occurrence_fix"] = out["similar"] + out["displaced"] + out["missing"] + dup + ins
        out[f"boundary_fix_{int(t * 1000)}"] = sum(
            (abs(a) > t) + (abs(b) > t) for (a, b), (h, r) in zip(zip(on, off), timed)
            if lexical(h["text"], r["text"]) in (0, 1))
        out[f"word_fix_{int(t * 1000)}"] = out["occurrence_fix"] + sum(
            1 for (a, b), (h, r) in zip(zip(on, off), timed)
            if lexical(h["text"], r["text"]) in (0, 1) and (abs(a) > t or abs(b) > t))
    out["lexical_ok"] = lexical_ok
    return out


def summarise(rows):
    keys = [k for k in rows[0] if isinstance(rows[0][k], (int, np.integer))]
    tot = {k: int(sum(r[k] for r in rows)) for k in keys}
    on = np.concatenate([r["on"] for r in rows]) if rows else np.array([])
    off = np.concatenate([r["off"] for r in rows]) if rows else np.array([])
    tot["precision"] = tot["lexical_ok"] / max(tot["hyp"], 1)
    tot["recall"] = tot["lexical_ok"] / max(tot["ref"], 1)
    for name, v in (("onset", on), ("offset", off)):
        a = np.abs(v)
        tot[f"{name}_bias_ms"] = 1000 * float(np.median(v)) if len(v) else None
        tot[f"{name}_median_ms"] = 1000 * float(np.median(a)) if len(a) else None
        tot[f"{name}_mean_ms"] = 1000 * float(np.mean(a)) if len(a) else None
        tot[f"{name}_p90_ms"] = 1000 * float(np.percentile(a, 90)) if len(a) else None
        tot[f"{name}_p95_ms"] = 1000 * float(np.percentile(a, 95)) if len(a) else None
        for t in (100, 200, 500):
            tot[f"{name}_over_{t}"] = int((a > t / 1000).sum())
    return tot
