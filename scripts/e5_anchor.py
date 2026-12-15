"""E5a: anchor-constrained alignment of written lyrics to lyrics-independent IPA posteriors.

1. Candidate anchors: every ASR observation (lead, backing, master; E4 cache) whose
   text matches a written word.  Each candidate is scored by
     - phonetic margin: forced CTC path of the word's eSpeak phones in a local window,
       relative to the unconstrained best label per frame (0 = the model agrees),
     - cross-source support: how many independent audio sources heard it there,
     - context: whether neighbouring written words also have candidates adjacent in time,
     - repetition ambiguity: how often the same word occurs in the written span.
2. Anchor chain: the highest-weight chain that increases in both lyric index and time
   (weighted longest increasing subsequence).  A locally confident candidate that breaks
   the order of many others is not chosen; every anchor is soft.
3. Between consecutive anchors the remaining written words are aligned by a constrained
   Viterbi pass whose start and end are both fixed by the anchors, with per-word skips
   (omissions) and a garbage state (performed material not in the lyrics).  Errors
   cannot propagate past the next anchor.
4. Output: aligned written words, plus lead-ASR words that no written word explains
   (ad-libs, repeats, inventions) as separate performed occurrences, plus unresolved
   voiced garbage regions as non-lexical events.
"""

import argparse
import glob
import json
from pathlib import Path
import sys
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

RATE = 16000
SKIP_PENALTY = 4.0      # log-units to omit a written word between anchors
GARBAGE_PENALTY = 1.2   # per-frame cost of explaining a frame as non-lyric material
SHIFT = -0.077          # frozen E4 calibration of Parakeet timestamps (fitted on development)
WINDOW = 0.2            # s around an ASR observation for the local phonetic check


class Evidence:
    def __init__(self, path):
        d = json.loads(Path(path).read_text())
        self.labels = d["labels"]
        self.index = {l: i for i, l in enumerate(self.labels)}
        V = len(self.labels)
        self.lp = np.asarray(d["logProbabilities"], dtype=np.float32).reshape(-1, V)
        self.hop, self.first, self.rate = d["frameHop"], d["firstFrameSample"], d["sampleRate"]
        self.blank = d["blankIndex"]
        self.best = self.lp.max(1)

    def frame(self, seconds):
        return int(np.clip(round((seconds * self.rate - self.first) / self.hop), 0, len(self.lp) - 1))

    def seconds(self, frame):
        return (self.first + frame * self.hop) / self.rate

    def phones(self, symbols):
        out = []
        for s in symbols:
            if s in self.index:
                out.append(self.index[s])
            else:  # split unknown multi-character symbols into known parts
                out += [self.index[c] for c in s if c in self.index]
        return out


def ctc_states(words):
    """Linear CTC state list for a word sequence: blank, p1, blank, p2, ... blank, with word bounds."""
    labels, owner, bounds = [], [], []
    for w, phones in enumerate(words):
        first = len(labels)
        for p in phones:
            labels += [-1, p]
            owner += [w, w]
        labels.append(-1)
        owner.append(w)
        bounds.append((first, len(labels) - 1))
    return labels, owner, bounds


def viterbi(ev, f0, f1, words):
    """Constrained alignment of ``words`` (phone index lists) inside frames [f0, f1).

    States: per word a CTC chain (blank-phone-blank...), plus one garbage state before each
    word and one at the end.  A word can be skipped with SKIP_PENALTY.  Returns per-word
    (start_frame, end_frame) or None, and the list of garbage frames.
    """
    words = [w for w in words]
    T = f1 - f0
    if T <= 0 or not words:
        return [None] * len(words), list(range(f0, f1))
    # Build states: G0, word0 chain, G1, word1 chain, ..., Gn
    lab, own, kind = [], [], []
    starts, ends = [], []
    for w, phones in enumerate(words):
        lab.append(-2); own.append(w); kind.append("g")
        s0 = len(lab)
        for p in phones:
            lab += [-1, p]; own += [w, w]; kind += ["b", "p"]
        lab.append(-1); own.append(w); kind.append("b")
        starts.append(s0); ends.append(len(lab) - 1)
    lab.append(-2); own.append(len(words)); kind.append("g")
    S = len(lab)
    preds = [[] for _ in range(S)]
    gidx = [i for i in range(S) if kind[i] == "g"]
    for i in range(S):
        preds[i].append((i, 0.0))
        if kind[i] == "g":
            w = own[i]
            if w > 0:
                prev_g = gidx[w - 1]
                preds[i].append((ends[w - 1], 0.0))          # finish previous word
                preds[i].append((ends[w - 1] - 1, 0.0))      # finish on its last phone
                preds[i].append((prev_g, SKIP_PENALTY))      # skip previous word entirely
        elif i == starts[own[i]] or (kind[i] == "p" and i == starts[own[i]] + 1):
            preds[i].append((gidx[own[i]], 0.0))            # enter word from its garbage
        else:
            preds[i].append((i - 1, 0.0))
            if kind[i] == "p" and i - 2 >= starts[own[i]] and lab[i - 2] != lab[i]:
                preds[i].append((i - 2, 0.0))
    K = max(len(p) for p in preds)
    pidx = np.zeros((S, K), dtype=np.int64)
    ppen = np.full((S, K), -np.inf, dtype=np.float32)
    for i, p in enumerate(preds):
        for k, (j, pen) in enumerate(p):
            pidx[i, k] = j
            ppen[i, k] = -pen
    lab_arr = np.array(lab)
    alpha = np.full(S, -np.inf, dtype=np.float32)
    alpha[0] = 0.0
    back = np.zeros((T, S), dtype=np.int16)
    for t in range(T):
        row = ev.lp[f0 + t]
        emit = np.where(lab_arr >= 0, row[np.maximum(lab_arr, 0)],
                        np.where(lab_arr == -1, row[ev.blank], ev.best[f0 + t] - GARBAGE_PENALTY))
        cand = alpha[pidx] + ppen
        k = cand.argmax(1)
        alpha = cand[np.arange(S), k] + emit
        back[t] = k
    # must end in final garbage or finishing the last word
    final = [S - 1, ends[-1], ends[-1] - 1]
    s = max(final, key=lambda i: alpha[i])
    path = np.empty(T, dtype=np.int64)
    for t in range(T - 1, -1, -1):
        path[t] = s
        s = pidx[s, back[t, s]]
    spans = [None] * len(words)
    garbage = []
    for t, st in enumerate(path):
        if kind[st] == "g":
            garbage.append(f0 + t)
        elif kind[st] == "p":
            w = own[st]
            a = spans[w]
            spans[w] = (f0 + t, f0 + t) if a is None else (a[0], f0 + t)
    return spans, garbage


def local_check(ev, phones, start, end):
    """Phonetic margin and span of one word near an ASR observation."""
    f0, f1 = ev.frame(start - WINDOW), ev.frame(end + WINDOW) + 1
    spans, garbage = viterbi(ev, f0, f1, [phones])
    if spans[0] is None:
        return -9.0, None
    a, b = spans[0]
    # margin: best expected phone per frame against the unconstrained best label (0 = agreement)
    lp_word = ev.lp[a:b + 1][:, list(phones) + [ev.blank]].max(1)  # expected phone or blank per frame
    margin = float(np.mean(lp_word - ev.best[a:b + 1]))
    return margin, (a, b)


def run_excerpt(case, evidence, obs, min_score=0.0, asr_timing=False):
    ctx = json.loads((case / "context.json").read_text())
    origin = ctx["origin"]
    plan = json.loads((case / "plan.json").read_text())
    words = json.loads((case / "words.json").read_text())
    pron = {p["wordID"]: p["variants"] for p in plan["pronunciations"]}
    ev = Evidence(evidence)
    phones = []
    for w in words:
        var = pron.get(w["id"]) or [{"syllables": []}]
        phones.append(ev.phones([ph["symbol"] for s in var[0]["syllables"] for ph in s["phones"]]))
    keyed = [e4.norm(w["text"]) for w in words]
    count = {}
    for k in keyed:
        count[k] = count.get(k, 0) + 1
    # observations on the evidence clock
    O = [dict(o, s=o["start"] - origin, e=o["end"] - origin) for o in obs]
    lead = sorted([o for o in O if o["source"] == "lead"], key=lambda o: o["s"])
    # 1. candidates
    cands = []
    for o in O:
        for i, w in enumerate(words):
            if not phones[i] or not e4.similar(w["text"], o["text"]):
                continue
            cands.append({"i": i, "o": o})
    # merge same (word, time) across sources into one candidate with support
    merged = []
    for c in sorted(cands, key=lambda c: (c["i"], c["o"]["s"])):
        m = next((x for x in merged if x["i"] == c["i"] and abs(x["s"] - c["o"]["s"]) < 0.15), None)
        if m:
            m["sources"].add(c["o"]["source"])
            if c["o"]["source"] == "lead":
                m["s"], m["e"] = c["o"]["s"], c["o"]["e"]
            continue
        merged.append({"i": c["i"], "s": c["o"]["s"], "e": c["o"]["e"], "sources": {c["o"]["source"]}})
    for c in merged:
        c["margin"], c["span"] = local_check(ev, phones[c["i"]], c["s"], c["e"])
    times = {}
    for c in merged:
        times.setdefault(c["i"], []).append(c["s"])
    for c in merged:
        ctxn = sum(1 for j in (c["i"] - 1, c["i"] + 1)
                   if any(abs(t - c["s"]) < 1.5 for t in times.get(j, [])))
        c["score"] = (2.0 + c["margin"] + 0.7 * np.log(len(c["sources"]))
                      + 0.5 * ctxn - 0.6 * np.log(count[keyed[c["i"]]]))
    # 2. weighted increasing chain (lyric index and time strictly increasing)
    C = sorted([c for c in merged if c["score"] > min_score], key=lambda c: (c["s"], c["i"]))
    best = [c["score"] for c in C]
    prev = [-1] * len(C)
    for b in range(len(C)):
        for a in range(b):
            if C[a]["i"] < C[b]["i"] and C[a]["e"] <= C[b]["s"] + 0.05:
                gap_words = C[b]["i"] - C[a]["i"] - 1
                gap_time = C[b]["s"] - C[a]["e"]
                pen = 0.3 * max(0.0, gap_words * 0.08 - gap_time)  # too many words squeezed into too little time
                v = best[a] + C[b]["score"] - pen
                if v > best[b]:
                    best[b], prev[b] = v, a
    chain = []
    b = int(np.argmax(best)) if best else -1
    while b >= 0:
        chain.append(C[b])
        b = prev[b]
    chain.reverse()
    # 3. constrained in-fill between anchors (anchor spans fixed from the phonetic check)
    spans = {}
    for c in chain:
        if c["span"]:
            spans[c["i"]] = c["span"]
    garbage = []
    bounds = [(-1, 0)] + [(c["i"], c["span"][1] + 1 if c["span"] else ev.frame(c["e"])) for c in chain]
    nexts = [(c["i"], c["span"][0] if c["span"] else ev.frame(c["s"])) for c in chain] + [(len(words), len(ev.lp))]
    for (ia, fa), (ib, fb) in zip(bounds, nexts):
        todo = list(range(ia + 1, ib))
        if not todo:
            garbage += list(range(fa, fb))
            continue
        got, g = viterbi(ev, fa, fb, [phones[i] or [ev.blank] for i in todo])
        garbage += g
        for i, sp in zip(todo, got):
            if sp:
                spans[i] = sp
    out = []
    anchor_at = {c["i"]: c for c in chain}
    for i, sp in sorted(spans.items()):
        c = anchor_at.get(i)
        w = {"text": words[i]["text"], "start": origin + ev.seconds(sp[0]),
             "end": origin + ev.seconds(sp[1] + 1), "source": "lead", "role": "written", "anchor": bool(c)}
        if c and asr_timing:  # anchored word: keep its calibrated ASR timing, phonetics only chose it
            w["start"], w["end"] = origin + c["s"] + SHIFT, origin + c["e"] + SHIFT
        out.append(w)
    # 4. lead ASR words no written word explains
    extra = [o for o in lead if not any(e4.overlap({"start": w["start"] - origin, "end": w["end"] - origin},
                                                    {"start": o["s"], "end": o["e"]}) > 0.02 for w in out)]
    for o in extra:
        sh = SHIFT if asr_timing else 0.0
        out.append({"text": o["text"], "start": o["start"] + sh, "end": o["end"] + sh, "source": "lead", "role": "asr-extra"})
    # voiced garbage runs (non-blank activity) as unresolved events
    events, run = [], []
    for f in garbage:
        active = ev.lp[f, ev.blank] < np.log(0.5)
        if active and run and f == run[-1] + 1:
            run.append(f)
        elif active:
            if len(run) >= 3:
                events.append(run)
            run = [f]
    if len(run) >= 3:
        events.append(run)
    unresolved = [{"start": origin + ev.seconds(r[0]), "end": origin + ev.seconds(r[-1] + 1)} for r in events]
    stats = {"candidates": len(merged), "anchors": len(chain), "written": len(words),
             "aligned": len(spans), "asr_extra": len(extra), "unresolved": len(unresolved)}
    return sorted(out, key=lambda w: w["start"]), unresolved, stats, chain


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--work", type=Path, required=True)
    p.add_argument("--evidence", type=Path, required=True)
    p.add_argument("--observations", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--min-score", type=float, action="append", default=None)
    args = p.parse_args()
    for ms, at in [(m, a) for m in (args.min_score or [0.0]) for a in (False, True)]:
        sys_all, sys_written, report = {}, {}, {}
        for case in sorted(c for c in args.work.iterdir() if c.is_dir()):
            k = case.name
            t0 = time.time()
            obs = json.loads(next(args.observations.glob(f"{k}*.json")).read_text())["words"]
            words, unresolved, stats, chain = run_excerpt(case, args.evidence / f"{k}-lead.json", obs, ms, at)
            stats["seconds"] = round(time.time() - t0, 1)
            origin = json.loads((case / "context.json").read_text())["origin"]
            sys_all[k] = words
            sys_written[k] = [w for w in words if w["role"] == "written"]
            report[k] = {"stats": stats, "unresolved": unresolved,
                         "anchors": [{"word": c["i"], "t": round(c["s"] + origin, 3), "score": round(float(c["score"]), 2),
                                      "sources": sorted(c["sources"]), "margin": round(c["margin"], 2)} for c in chain]}
            print(ms, k, stats, file=sys.stderr)
        tag = f"min{ms:g}" + ("_asrtimed" if at else "")
        if at:
            # Lyric-corrected lead ASR: every lead ASR word keeps its calibrated timing; where an
            # aligned written word covers it, the written spelling replaces the heard one.
            fixed = {}
            for case in sorted(c for c in args.work.iterdir() if c.is_dir()):
                k = case.name
                obs = json.loads(next(args.observations.glob(f"{k}*.json")).read_text())["words"]
                written = [w for w in sys_written[k]]
                rows = []
                for o in sorted([o for o in obs if o["source"] == "lead"], key=lambda o: o["start"]):
                    w = dict(o, start=o["start"] + SHIFT, end=o["end"] + SHIFT)
                    cover = max(written, key=lambda x: e4.overlap(x, w), default=None)
                    if cover and e4.overlap(cover, w) > 0.5 * (w["end"] - w["start"]):
                        w["heard"], w["text"] = w["text"], cover["text"]
                    rows.append(w)
                fixed[k] = rows
            (args.out / f"E5a_lyric_corrected_lead_{tag}.json").write_text(json.dumps(fixed))
        (args.out / f"E5a_anchor_{tag}_written+asr-extra.json").write_text(json.dumps(sys_all))
        (args.out / f"E5a_anchor_{tag}_written_only.json").write_text(json.dumps(sys_written))
        (args.out / f"E5a_report_{tag}.json").write_text(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
