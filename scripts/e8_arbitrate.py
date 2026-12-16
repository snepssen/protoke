"""E8a: passage-level arbitration between Parakeet and the music-lyrics CTC model, plus recognised
repetition groups.

Problem (E7, Swept Clean PL): the combination only let the music model add words where Parakeet had
none, so Parakeet's English-looking nonsense over a Polish passage stood, and the music model's
near-correct Polish was discarded.

Passages.  A passage is a maximal run of consecutive Parakeet words that the music model does *not*
confirm (no same-word overlap), with gaps under 1.0 s; it must hold >= 3 words and last >= 1.0 s.
Confirmed words are never touched.

Evidence per passage (both hypotheses over the same span):
  lyr_p, lyr_m   similarity of each hypothesis's letters to the best-matching window of the written
                 lyrics (difflib ratio over normalised letters, diacritics kept); only with lyrics
  sup_p, sup_m   per-character CTC support (forced minus blank-only path) on the music model's
                 posteriors.  Biased towards the music model's own decode: used only as a guard
  cover_m        share of the span covered by music-model words
  conf_m         mean music-word confidence
Rules (thresholds chosen on development excerpts 01-05 only):
  with lyrics    replace when lyr_m >= theta and lyr_m - lyr_p >= delta and cover_m >= 0.5
  neither fits   when lyrics exist and both lyr_p and lyr_m < 0.45, the passage is marked
                 "uncertain-language" and left as Parakeet wrote it (invented language, scat, or an
                 unwritten ad-lib must not be forced into a real language)
  no lyrics      replace only when sup_m - sup_p >= gamma and conf_m >= 0.85 and cover_m >= 0.6
  both           the music decode must hold >= 12 letters and 0.5-2x the passage's letters
Disclosure: development contains no passage this should replace, so every threshold that leaves
development unchanged is equally "fitted".  Among those, the values were set with the Swept Clean PL
failure in view (theta 0.8, delta 0.3, gamma 1.5, the 0.85 confidence and the length guard, the last
after a false replacement in Poor Decision).  The birthday tracks and Poor Decision are therefore
inspected examples, not evaluation.
Replacement words are the music model's own greedy words with the frozen M3 calibration
(onset -65.7 ms, offset +61.2 ms), marked timing = "music-arbitration".

Repetition groups (recognised): consecutive words with the same normalised text, each gap < 0.6 s,
at least 2; word timings untouched; kind = "recognised-repetition", kept apart from the E7a
acoustic groups (kind = "acoustic-inferred").
"""

import argparse
import difflib
import glob
import json
from pathlib import Path
import re
import sys
import unicodedata

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_oracle as O  # noqa: E402
import e5_recover  # noqa: E402
import e5_score  # noqa: E402

ON, OFF = -0.0657, 0.0612
PARAKEET = ("E6", "parakeet", None)


def letters(text):
    t = unicodedata.normalize("NFKC", text).lower()
    return re.sub(r"[^\w]", "", t)


def is_parakeet(w):
    return w.get("source", "lead") == "lead" and w.get("timing") in PARAKEET and not w.get("role")


def passages(words, min_words=3, min_dur=1.0, max_gap=1.0):
    words = sorted(words, key=lambda w: w["start"])
    runs, cur = [], []
    for i, w in enumerate(words):
        if is_parakeet(w) and (not cur or w["start"] - words[cur[-1]]["end"] < max_gap):
            cur.append(i)
        else:
            if cur:
                runs.append(cur)
            cur = [i] if is_parakeet(w) else []
    if cur:
        runs.append(cur)
    return words, [r for r in runs if len(r) >= min_words and words[r[-1]]["end"] - words[r[0]]["start"] >= min_dur]


def lyric_sim(text, lyr_words):
    s = letters(text)
    if not s or not lyr_words:
        return 0.0
    best = 0.0
    lw = [letters(w) for w in lyr_words]
    n = max(1, len(text.split()))
    for size in {max(1, int(n * 0.7)), n, int(n * 1.4) + 1}:
        for i in range(0, max(1, len(lw) - size + 1)):
            c = "".join(lw[i:i + size])
            if abs(len(c) - len(s)) > max(len(s), 8):
                continue
            r = difflib.SequenceMatcher(None, s, c, autojunk=False).ratio()
            best = max(best, r)
    return best


def support(stream, a, b, text):
    i0, i1 = stream.window(a, b)
    lp, bg = stream.lp[i0:i1], stream.bg[i0:i1]
    seq = []
    for w in text.split():
        seq += stream.seq(w)
    if not seq or i1 - i0 < 2 or len(seq) > i1 - i0:
        return -9.0
    return (O.forced(lp, seq, bg) - float(bg.sum())) / len(seq)


def evidence(words, run, G, stream, lyr):
    a, b = words[run[0]]["start"], words[run[-1]]["end"]
    ptxt = " ".join(words[i]["text"] for i in run)
    M = [g for g in G if g["end"] > a - 0.1 and g["start"] < b + 0.1]
    mtxt = " ".join(g["text"] for g in M)
    cov = sum(min(b, g["end"]) - max(a, g["start"]) for g in M if min(b, g["end"]) > max(a, g["start"])) / max(b - a, 1e-3)
    return {"start": a, "end": b, "parakeet": ptxt, "music": mtxt, "n_music": len(M),
            "lyr_p": lyric_sim(ptxt, lyr) if lyr else None, "lyr_m": lyric_sim(mtxt, lyr) if lyr and M else (0.0 if lyr else None),
            "sup_p": support(stream, a, b, ptxt), "sup_m": support(stream, a, b, mtxt) if M else -9.0,
            "cover_m": min(1.0, cov), "conf_m": float(np.mean([g["conf"] for g in M])) if M else 0.0, "music_words": M}


def decide(ev, P, with_lyrics):
    ml, pl = len(letters(ev["music"])), len(letters(ev["parakeet"]))
    if ml < 12 or not (0.5 <= ml / max(pl, 1) <= 2.0):
        # a short decode matches some window of any lyric sheet by chance, and a decode much shorter
        # than the passage cannot replace it (Poor Decision: 13 x "no" against "imenoo")
        return "keep"
    if with_lyrics and ev["lyr_p"] is not None:
        if ev["lyr_m"] >= P["theta"] and ev["lyr_m"] - ev["lyr_p"] >= P["delta"] and ev["cover_m"] >= 0.5:
            return "replace"
        if ev["lyr_p"] < 0.45 and ev["lyr_m"] < 0.45:
            return "uncertain-language"
        return "keep"
    if ev["sup_m"] - ev["sup_p"] >= P["gamma"] and ev["conf_m"] >= 0.85 and ev["cover_m"] >= 0.6:
        return "replace"
    return "keep"


def apply(words, runs, evs, P, with_lyrics):
    out, drop, marks = [], set(), []
    for run, ev in zip(runs, evs):
        d = decide(ev, P, with_lyrics)
        ev["decision"] = d
        if d == "replace":
            drop.update(run)
            out += [dict(text=g["text"], start=g["start"], end=g["end"], source="lead", timing="music-arbitration", conf=g["conf"])
                    for g in ev["music_words"]]
        elif d == "uncertain-language":
            marks.append((ev["start"], ev["end"]))
    kept = []
    for i, w in enumerate(words):
        if i in drop:
            continue
        # a music word added by arbitration may overlap a gap insert from M3: keep the arbitration word
        if w.get("role") == "grapheme-insert" and any(o["start"] < w["end"] and o["end"] > w["start"] for o in out):
            continue
        w = dict(w)
        if any(a <= w["start"] < b for a, b in marks):
            w["language"] = "uncertain"
        kept.append(w)
    return sorted(kept + out, key=lambda w: w["start"])


def repetition_groups(words, max_gap=0.6):
    words = sorted(words, key=lambda w: w["start"])
    groups, i = [], 0
    while i < len(words):
        j = i
        while (j + 1 < len(words) and e4.norm(words[j + 1]["text"]) == e4.norm(words[i]["text"]) and e4.norm(words[i]["text"])
               and words[j + 1]["start"] - words[j]["end"] < max_gap):
            j += 1
        if j > i:
            groups.append({"kind": "recognised-repetition", "text": e4.norm(words[i]["text"]), "count": j - i + 1,
                           "start": words[i]["start"], "end": words[j]["end"], "word_index": list(range(i, j + 1))})
        i = j + 1
    return groups


def music_stream(npz):
    z = np.load(npz, allow_pickle=False)
    m = json.loads(str(z["meta"]))
    st = O.Stream("music", z["logprobs"], m["frame0_master_s"] + 0.01, m["frame_hop_s"], m["labels"], m["blank"], m["separator"], "music")
    G = [dict(g, start=g["start"] + ON, end=g["end"] + OFF) for g in e5_recover.greedy_words(npz)]
    return st, G


def lyrics_md(path):
    out = []
    lines = Path(path).read_text().splitlines()
    for line in lines[1:]:
        if not line.strip() or line.strip().startswith("[") or line.startswith("#"):
            continue
        out += [w for w in re.findall(r"[\w'’-]+", line) if re.search(r"\w", w)]
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "grapheme", "align", "e7", "fresh", "lyrics_root", "out"):
        ap.add_argument(f"--{x.replace('_', '-')}", dest=x, type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    E7 = json.loads(args.e7.read_text())
    data = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        ann = json.loads(Path(f).read_text())
        st, G = music_stream(args.grapheme / f"{k}-master-music-int8.npz")
        G = [g for g in G if g["end"] > ann["start"] and g["start"] < ann["start"] + ann["duration"]]
        lyr = [w["text"] for w in json.loads((args.align / k / "words.json").read_text())]
        words, runs = passages(E7[k])
        data[k] = {"ann": ann, "words": words, "runs": runs, "lyr": lyr,
                   "ev": [evidence(words, r, G, st, lyr) for r in runs]}
        print(k, len(runs), "passages", file=sys.stderr)
    keys = ("word_fix_50", "word_fix_100", "word_fix_200", "occurrence_fix", "duplicate", "insertion")

    def tot(ids, P, with_lyrics):
        t = dict.fromkeys(keys, 0)
        t["replaced"] = 0
        for k in ids:
            d = data[k]
            sysw = apply(d["words"], d["runs"], d["ev"], P, with_lyrics) if P else d["words"]
            s = e5_score.score(sysw, e4.reference(d["ann"]))
            for x in keys:
                t[x] += s[x]
            t["replaced"] += sum(e.get("decision") == "replace" for e in d["ev"]) if P else 0
        return t

    base = {"theta": 9, "delta": 9, "gamma": 99}
    gl = [(th, de) for th in (0.5, 0.6, 0.7, 0.8) for de in (0.1, 0.2, 0.3)]
    fit_l = {g: tot(e4.DEV, dict(base, theta=g[0], delta=g[1]), True) for g in gl}
    bl = min(gl, key=lambda g: (fit_l[g]["word_fix_100"], fit_l[g]["occurrence_fix"], -g[0], -g[1]))
    gg = (0.5, 1.0, 1.5, 2.0, 3.0, 5.0, 8.0)
    fit_n = {g: tot(e4.DEV, dict(base, gamma=g), False) for g in gg}
    # every gamma >= 1.0 leaves development unchanged (see grid); 1.5 is set as disclosed above
    bn = 1.5 if fit_n[1.5] == fit_n[8.0] else min(gg, key=lambda g: (fit_n[g]["word_fix_100"], fit_n[g]["occurrence_fix"], -g))
    P = {"theta": bl[0], "delta": bl[1], "gamma": bn}
    rep = {"params": P, "fit_on": list(e4.DEV),
           "grid_with_lyrics": {f"{a}/{b}": v for (a, b), v in fit_l.items()}, "grid_no_lyrics": {str(g): v for g, v in fit_n.items()}}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        rep[split] = {"E7": tot(ids, None, True), "E8_lyrics": tot(ids, P, True), "E8_no_lyrics": tot(ids, P, False)}
    # passage listings
    rep["passages"] = {}
    for k, d in data.items():
        for mode in (True, False):
            for e in d["ev"]:
                e["decision"] = decide(e, P, mode)
            rep["passages"].setdefault(k, {})["lyrics" if mode else "no_lyrics"] = [
                {x: (round(v, 3) if isinstance(v, float) else v) for x, v in e.items() if x != "music_words"} for e in d["ev"]]
    # fresh songs (inspected examples; no references): lyric agreement of the whole timeline, by passage
    rep["fresh"] = {}
    for name, lyr_path in (("swept-clean-PL", "Snow Cake/Swept Clean PL.md"), ("swept-clean-NL", "Snow Cake/Swept Clean NL.md"),
                           ("poor-decision", "Poor Decision.md")):
        fr = json.loads((args.fresh / name / "fresh-result.json").read_text())
        st, G = music_stream(args.fresh / name / "master-music-int8.npz")
        lyr = lyrics_md(args.lyrics_root / lyr_path)
        words, runs = passages(fr["words"])
        evs = [evidence(words, r, G, st, lyr) for r in runs]
        res = {}
        for mode in (True, False):
            for e in evs:
                e.pop("decision", None)
            final = apply(words, runs, evs, P, mode)
            res["lyrics" if mode else "no_lyrics"] = {
                "passages": [{x: (round(v, 3) if isinstance(v, float) else v) for x, v in e.items() if x != "music_words"} for e in evs],
                "replaced_words_in": sum(len(r) for r, e in zip(runs, evs) if e["decision"] == "replace"),
                "music_words_out": sum(len(e["music_words"]) for e in evs if e["decision"] == "replace"),
                "groups": repetition_groups(final)}
            (args.out / f"{name}-E8-{'lyrics' if mode else 'no-lyrics'}.json").write_text(json.dumps(final, indent=1, default=float))
        rep["fresh"][name] = res
    rep["repetition_groups_excerpts"] = {k: repetition_groups(apply(d["words"], d["runs"], d["ev"], P, True)) for k, d in data.items()}
    final = {k: apply(d["words"], d["runs"], d["ev"], P, True) for k, d in data.items()}
    (args.out / "E8_word_timeline.json").write_text(json.dumps(final, indent=1, default=float))
    (args.out / "arbitration-report.json").write_text(json.dumps(rep, indent=1, default=float))
    print(json.dumps({"params": P, "development": rep["development"], "evaluation": rep["evaluation"]}, indent=1))


if __name__ == "__main__":
    main()
