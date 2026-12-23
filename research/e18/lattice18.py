"""Small pronunciation lattices with explicitly optional and unaligned sound groups."""
from functools import lru_cache
import re
import subprocess
import numpy as np

VOWELS = set('aeiouɑɐɒæɛɜɚɝəɪʊɔʌɨʉɘɵɯɤʏøœɞɶ')
REDUCTIONS = {
    'and': [('ənd', 'ə_n_d'), ('ən', 'ə_n'), ('n', 'n')],
    'the': [('weak article', 'ð_ə')],
    'to': [('tə', 't_ə')],
    'of': [('əv', 'ə_v'), ('ə', 'ə')],
    'has': [('əz', 'ə_z'), ('z', 'z')],
    'have': [('əv', 'ə_v'), ('v', 'v')],
    'them': [('əm', 'ə_m')],
    'you': [('yə', 'j_ə')],
    'going': [('goin', 'ɡ_oʊ_ɪ_n')],
    'because': [('cause', 'k_ʌ_z')],
}


def token(text):
    return ''.join(c for c in text.lower().replace('’', "'") if c.isalnum() or c == "'").strip("'")


@lru_cache(maxsize=2048)
def phones(text):
    clean = token(text)
    if not clean:
        return ()
    ipa = subprocess.run(['espeak-ng', '-q', '--ipa=1', '-v', 'en-us', clean],
                         check=True, capture_output=True, text=True).stdout.strip()
    return tuple(x for x in re.split(r'[_\s]+', ipa.replace('ˈ', '').replace('ˌ', '')) if x)


def family(phone):
    if any(v in VOWELS for v in phone):
        return 'vowel'
    if phone.rstrip('ː') in {'m', 'n', 'ŋ', 'ɲ'}:
        return 'nasal'
    if any(c in 'szʃʒfvhθðxɦç' for c in phone):
        return 'noise'
    if any(c in 'ptkbdɡgɾʔ' for c in phone):
        return 'closure'
    return 'unknown'


def group(seq):
    groups = []
    for p in seq:
        f = family(p)
        if groups and groups[-1][0] == f and f != 'unknown':
            groups[-1] = f, groups[-1][1] + (p,)
        else:
            groups.append((f, (p,)))
    return tuple(groups)


def routes(raw, supplied=None):
    seen = set()
    result = []
    def add(text, seq, kind, penalty):
        key = (kind, seq)
        if key not in seen and seq:
            seen.add(key)
            result.append(dict(text=text, groups=group(seq), kind=kind, penalty=penalty))
    for label, text in [('recognised', raw), ('supplied', supplied)]:
        if not text or (label == 'supplied' and token(text) == token(raw)):
            continue
        seq = phones(text)
        add(text, seq, label, 0 if label == 'recognised' else .16)
        for variant, alt in REDUCTIONS.get(token(text), []):
            add(text, tuple(alt.split('_')), 'reduction:' + variant, .18)
        if len(seq) > 2 and seq[-1] in {'t', 'd', 'h'}:
            add(text, seq[:-1], 'reduced-final', .24)
        if label == 'recognised' and seq and len(seq) <= 11:
            nucleus = next((i+1 for i, p in enumerate(seq) if family(p) == 'vowel'), 1)
            add(text, seq[:nucleus]+seq, 'stutter', .42)
            add(text, seq+seq, 'repeat', .60)
            if nucleus < len(seq):
                add(text, seq[:nucleus], 'fragment', .40)
    result.append(dict(text=raw, groups=(), kind='omission', penalty=.60))
    return result


def group_alignment(groups, candidates, a, b, rate):
    """Match ordered groups to physically timed spans, retaining unmatched groups."""
    if not groups:
        return 0., []
    ordered = sorted((u for u in candidates if u['start'] >= a-.012*rate and
                      u['end'] <= b+.012*rate), key=lambda u: (u['end'], u['start'], u['id']))
    if len(ordered) > 20:
        ordered = sorted(sorted(ordered, key=lambda u: (-u['score'], u['id']))[:20],
                         key=lambda u: (u['end'], u['start'], u['id']))
    starts = np.array([u['start'] for u in ordered])
    ends = np.array([u['end'] for u in ordered])
    prefix = np.searchsorted(ends, starts + .008*rate, side='right').clip(0, len(ends))
    prefix = np.minimum(prefix, np.arange(len(ordered)))
    count = len(ordered)
    values = np.zeros((len(groups)+1, count+1))
    moves = np.zeros((len(groups)+1, count+1), 'b')
    for i, (kind, _) in enumerate(groups, 1):
        values[i,0] = values[i-1,0] - .32
        for j,u in enumerate(ordered, 1):
            p = u['sound']['probability'].get(kind, 0.)
            relative = ((u['start']+u['end'])/2-a)/max(1,b-a)
            preferred = (i-.5)/len(groups)
            utility = .9*p+.28*u['score']-.46-.28*abs(relative-preferred)
            if p < .33 or kind == 'unknown':
                utility = -np.inf
            options = (values[i,j-1], values[i-1,j]-.32, values[i-1,prefix[j-1]]+utility)
            step = int(np.argmax(options))
            values[i,j] = options[step]
            moves[i,j] = step
    i,j = len(groups),count
    links = []
    while i:
        f, p = groups[i-1]
        step = moves[i,j] if j else 1
        if step == 2:
            u = ordered[j-1]
            links.append(dict(family=f, phones=p, occurrenceId=u['id'], start=u['start'], end=u['end']))
            i,j = i-1,prefix[j-1]
        elif step == 1:
            links.append(dict(family=f, phones=p, occurrenceId=None, start=None, end=None))
            i -= 1
        else:
            j -= 1
    return float(values[-1,-1]), links[::-1]
