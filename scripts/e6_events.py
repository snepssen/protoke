"""E6b/E6d: an acoustic event layer that does not depend on lexical decoding.

Frame grid 10 ms on the master clock.  Per-frame evidence (all lyric-independent):
  lead stem: level, low band, high band, flatness, flux (10/25 ms features), pYIN voicing
  backing stem: level;  master: level minus lead level (how much of the mix is not lead vocal)
  music model on the master: non-blank character mass (1 - P(blank) - P(filler)); VAD probability,
  voicing logit (aux heads from the int8 graph's final hidden state) when available
Labels for fitting: frames inside any annotated lead or both-lane event, of any kind (word, partial,
repeat, vocalise).  Only development excerpts are used for fitting the detector and its threshold.

Compared detectors: CTC non-blank mass alone (tests "blank is not silence"), lead level alone, VAD head
alone, pYIN voicing alone, and a logistic-regression combination.

Timeline (written per excerpt): activity regions > voiced / unvoiced segments > nucleus candidates
(low-band peaks inside voiced segments) and articulation onsets (flux peaks), with linguistic
hypotheses (M3 words, music-model greedy words) linked by overlap.  Every event keeps its own
confidence; an interpretation has a separate confidence.  Categories per region:
  lexical-reliable    an M3 word whose onset both recognisers agree on overlaps it
  lexical-uncertain   only one recogniser offers a word
  unlabelled          active, no word hypothesis
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np
from scipy.signal import find_peaks
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import roc_auc_score

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_recover  # noqa: E402

STEP = 0.01
MASTER_RATE = 48000


def interp(t_src, v, t):
    return np.interp(t, t_src, np.nan_to_num(v), left=np.nan_to_num(v)[0], right=np.nan_to_num(v)[-1])


def relative_levels(cols):
    """Levels relative to the recording's own loud level (95th percentile of the lead level), so the
    detector does not depend on loudness, sample rate or FFT size.  Added in E6 after the first
    evaluation run, because the absolute version failed to transfer to 22 kHz fixtures."""
    ref = np.percentile(cols["lead_rms"], 95)
    for c in ("lead_rms", "lead_low", "lead_high", "back_rms"):
        cols[c] = cols[c] - ref


def load_feats(cache, k, src):
    z = np.load(cache / f"{k}-{src}.npz")
    return {key: z[key] for key in z.files}


def frame_table(k, ann, args):
    t = np.arange(ann["start"], ann["start"] + ann["duration"], STEP)
    lead, master, back = (load_feats(args.cache, k, s) for s in ("lead", "master", "backing"))
    cols = {}
    for nm in ("rms", "low", "high", "flat", "flux"):
        cols[f"lead_{nm}"] = interp(lead["10__t"], lead[f"10__{nm}"], t)
    cols["lead_hilo"] = cols["lead_high"] - cols["lead_low"]
    cols["back_rms"] = interp(back["10__t"], back["10__rms"], t)
    relative_levels(cols)
    cols["master_minus_lead"] = interp(master["10__t"], master["10__rms"], t) - cols["lead_rms"]
    cols["voicing"] = interp(lead["pitch__t"], lead["pitch__voicing"], t)
    z = np.load(args.grapheme / f"{k}-master-music-int8.npz")
    m = json.loads(str(z["meta"]))
    P = np.exp(z["logprobs"].astype(np.float32))
    tm = m["frame0_master_s"] + 0.01 + np.arange(len(P)) * m["frame_hop_s"]
    cols["ctc_nonblank"] = interp(tm, 1 - P[:, m["blank"]] - P[:, m["separator"]], t)
    h = args.heads / f"{k}-master-heads.npz" if args.heads else None
    if h and h.exists():
        zh = np.load(h)
        th = json.loads(str(zh["meta"]))["frame0_master_s"] + 0.01 + np.arange(len(zh["vad"])) * 0.02
        cols["vad"] = interp(th, 1 / (1 + np.exp(-zh["vad"])), t)
        cols["ctc_voicing"] = interp(th, zh["voicing"], t)
    y = np.zeros(len(t), bool)
    for e in ann["events"]:
        if e["source"] in ("lead", "both"):
            y |= (t >= e["songStart"]) & (t < e["songEnd"])
    return t, cols, y


def regions(t, mask, min_dur=0.04, merge=0.06):
    out, i, n = [], 0, len(mask)
    while i < n:
        if mask[i]:
            j = i
            while j < n and mask[j]:
                j += 1
            out.append([t[i], t[j - 1] + STEP])
            i = j
        else:
            i += 1
    merged = []
    for a, b in out:
        if merged and a - merged[-1][1] <= merge:
            merged[-1][1] = b
        else:
            merged.append([a, b])
    return [r for r in merged if r[1] - r[0] >= min_dur]


def covered(e, regs, frac=0.5):
    a, b = e["songStart"], e["songEnd"]
    if b <= a:
        return False
    ov = sum(max(0, min(b, r[1]) - max(a, r[0])) for r in regs)
    return ov / (b - a) >= frac


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--cache", type=Path, required=True, help="e6_features cache")
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--heads", type=Path, help="folder with <k>-master-heads.npz (e6_infer --hidden output)")
    p.add_argument("--M3", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    M3 = json.loads(args.M3.read_text())
    data = {k: frame_table(k, anns[k], args) for k in sorted(anns)}
    names = [c for c in data["01"][1] if all(c in data[k][1] for k in data)]
    X = {k: np.column_stack([data[k][1][c] for c in names]) for k in data}
    dev = [k for k in data if k in e4.DEV]
    Xd, yd = np.vstack([X[k] for k in dev]), np.concatenate([data[k][2] for k in dev])
    mu, sd = Xd.mean(0), Xd.std(0) + 1e-9
    clf = LogisticRegression(max_iter=2000, class_weight="balanced").fit((Xd - mu) / sd, yd)
    score = {k: clf.predict_proba((X[k] - mu) / sd)[:, 1] for k in data}
    singles = {"ctc_nonblank": "ctc_nonblank", "lead_rms": "lead_rms", "voicing": "voicing"}
    if "vad" in names:
        singles["vad"] = "vad"
    # frame AUCs
    report = {"features": names, "coef": dict(zip(names, map(float, clf.coef_[0]))), "auc": {}, "events": {}}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        yy = np.concatenate([data[k][2] for k in ids])
        report["auc"][split] = {"combined": float(roc_auc_score(yy, np.concatenate([score[k] for k in ids])))}
        for nm, col in singles.items():
            report["auc"][split][nm] = float(roc_auc_score(yy, np.concatenate([data[k][1][col] for k in ids])))
    # thresholds on development: Youden's J (balanced true/false positive rate), per detector
    def best_thr(vals, ys):
        best = (-1, 0.5)
        for q in np.linspace(0.02, 0.98, 49):
            th = np.quantile(vals, q)
            pr = vals >= th
            j = pr[ys].mean() - pr[~ys].mean()
            best = max(best, (j, th))
        return best[1]
    dets = {"combined": score}
    for nm, col in singles.items():
        dets[nm] = {k: data[k][1][col] for k in data}
    thr = {nm: best_thr(np.concatenate([v[k] for k in dev]), yd) for nm, v in dets.items()}
    report["thresholds_dev"] = {k: float(v) for k, v in thr.items()}
    (args.out / "detector-model.json").write_text(json.dumps({
        "features": names, "mu": mu.tolist(), "sd": sd.tolist(), "coef": clf.coef_[0].tolist(),
        "intercept": float(clf.intercept_[0]), "threshold": float(thr["combined"]),
        "fitted_on": sorted(dev), "label": "frames inside annotated lead/both-lane events of any kind"}, indent=1))
    # frame-level results: share of frames detected inside annotated lead events by kind and voicing,
    # and false alarms in annotated gaps (frames >= 80 ms from any event of any lane)
    for nm, v in dets.items():
        for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
            agg = {}
            for k in ids:
                t, cols, y = data[k]
                act = v[k] >= thr[nm]
                ann = anns[k]
                gap = np.ones(len(t), bool)
                for e in ann["events"]:
                    gap &= ~((t >= e["songStart"] - 0.08) & (t < e["songEnd"] + 0.08))
                    if e["source"] not in ("lead", "both"):
                        continue
                    i = (t >= e["songStart"]) & (t < e["songEnd"])
                    if not i.any():
                        continue
                    voiced = cols["voicing"][i] >= 0.5
                    no_word = not any(w["start"] < e["songEnd"] and w["end"] > e["songStart"] for w in M3[k])
                    groups = [e["kind"], "all"] + (["no-M3-word"] if no_word else []) + \
                             (["added-by-annotator"] if not e.get("prefilled") else [])
                    for g in groups:
                        r = agg.setdefault(g, [0, 0])
                        r[0] += int(act[i].sum()); r[1] += int(i.sum())
                    for g, m in (("voiced-frames", voiced), ("unvoiced-frames", ~voiced)):
                        r = agg.setdefault(g, [0, 0])
                        r[0] += int(act[i][m].sum()); r[1] += int(m.sum())
                    if nm == "ctc_nonblank":
                        r = agg.setdefault("blank-dominant-inside-events", [0, 0])
                        r[0] += int((cols["ctc_nonblank"][i] < 0.5).sum()); r[1] += int(i.sum())
                r = agg.setdefault("false-alarm-in-gaps", [0, 0])
                r[0] += int(act[gap].sum()); r[1] += int(gap.sum())
            report["events"].setdefault(nm, {})[split] = {g: {"hit": a, "frames": n, "rate": round(a / n, 3) if n else None}
                                                         for g, (a, n) in agg.items()}
    # timelines with the combined detector
    for k in data:
        t, cols, y = data[k]
        regs = regions(t, score[k] >= thr["combined"])
        G = e5_recover.greedy_words(args.grapheme / f"{k}-master-music-int8.npz")
        tl = []
        feats = load_feats(args.cache, k, "lead")
        for ri, (a, b) in enumerate(regs):
            i0, i1 = np.searchsorted(t, [a, b])
            conf = float(np.mean(score[k][i0:i1]))
            v = cols["voicing"][i0:i1]
            vm = v >= 0.5
            segs = []
            for va, vb in regions(t[i0:i1], vm, 0.03, 0.02):
                segs.append({"type": "voiced", "start": va, "end": vb})
            for ua, ub in regions(t[i0:i1], ~vm & (cols["lead_hilo"][i0:i1] > -20), 0.02, 0.02):
                segs.append({"type": "unvoiced", "start": ua, "end": ub})
            lt, low = feats["10__t"], feats["10__low"]
            nuclei = []
            for s in segs:
                if s["type"] != "voiced":
                    continue
                j0, j1 = np.searchsorted(lt, [s["start"], s["end"]])
                if j1 - j0 > 3:
                    pk, _ = find_peaks(low[j0:j1], distance=8, prominence=3)
                    nuclei += [float(lt[j0 + q]) for q in pk]
            ft, flux = feats["5__t"], feats["5__flux"]
            j0, j1 = np.searchsorted(ft, [a, b])
            pk, _ = find_peaks(flux[j0:j1], distance=8, prominence=np.std(flux) * 1.5) if j1 - j0 > 3 else ([], None)
            onsets = [float(ft[j0 + q]) for q in pk]
            m3 = [w for w in M3[k] if w["start"] < b and w["end"] > a]
            gw = [w for w in G if w["start"] < b and w["end"] > a]
            hyps = [{"text": w["text"], "start": w["start"], "end": w["end"], "source": "M3",
                     "agreement": "music+parakeet" if w.get("timing") == "music-ctc" else
                     ("music-only" if w.get("role") == "grapheme-insert" else "parakeet-only")} for w in m3]
            # active stretches inside the region that no word hypothesis (M3 or music greedy) covers
            cover = np.zeros(i1 - i0, bool)
            # M3 words only: a greedy CTC word's extent runs across blank frames (e.g. one "word" spanning a
            # 5 s scat), so it is not evidence that the span is explained
            for w in m3:
                cover |= (t[i0:i1] >= w["start"]) & (t[i0:i1] < w["end"])
            unexplained = []
            for ua, ub in regions(t[i0:i1], ~cover & (score[k][i0:i1] >= thr["combined"]), 0.15, 0.05):
                j0, j1 = np.searchsorted(t, [ua, ub])
                unexplained.append({"start": ua, "end": ub, "voicing_mean": float(np.mean(cols["voicing"][j0:j1])),
                                    "hilo_mean_db": float(np.mean(cols["lead_hilo"][j0:j1])),
                                    "articulation_onsets": sum(ua <= o < ub for o in onsets),
                                    "label": None, "label_confidence": None})
            if any(h["agreement"] == "music+parakeet" for h in hyps):
                cat, icf = "lexical-reliable", 0.9
            elif hyps or gw:
                cat, icf = "lexical-uncertain", 0.5
            else:
                cat, icf = "unlabelled", None
            tl.append({"id": f"{k}:region:{int(round(a * MASTER_RATE))}", "start_s": a, "end_s": b,
                       "start_sample": int(round(a * MASTER_RATE)), "end_sample": int(round(b * MASTER_RATE)),
                       "boundary_uncertainty_s": 0.02, "event_confidence": conf, "streams": ["lead", "master"],
                       "voicing_mean": float(np.mean(v)) if len(v) else None,
                       "f0_hz_median": float(np.median(interp(feats["pitch__t"], feats["pitch__f0"], t[i0:i1])[vm]))
                       if vm.any() else None,
                       "segments": segs, "nucleus_candidates": nuclei, "articulation_onsets": onsets,
                       "unexplained_spans": unexplained,
                       "interpretation": {"category": cat, "confidence": icf, "hypotheses": hyps,
                                          "music_greedy": [w["text"] for w in gw]}})
        ann = anns[k]
        spans = [u for r in tl for u in r["unexplained_spans"]]
        nonword = [e for e in ann["events"] if e["source"] in ("lead", "both") and e["kind"] != "word"]
        anyev = [(e["songStart"], e["songEnd"]) for e in ann["events"]]
        sp = report.setdefault("unexplained", {}).setdefault("development" if k in e4.DEV else "evaluation",
                                                            {"spans": 0, "span_s": 0.0, "spans_on_annotated_events": 0,
                                                             "spans_on_nonword_events": 0, "nonword_events": 0,
                                                             "nonword_events_touched": 0, "words_without_M3_word": 0,
                                                             "words_without_M3_word_touched": 0})
        sp["spans"] += len(spans); sp["span_s"] += sum(u["end"] - u["start"] for u in spans)
        sp["spans_on_annotated_events"] += sum(any(u["start"] < b and u["end"] > a for a, b in anyev) for u in spans)
        sp["spans_on_nonword_events"] += sum(any(u["start"] < e["songEnd"] and u["end"] > e["songStart"] for e in nonword) for u in spans)
        sp["nonword_events"] += len(nonword)
        sp["nonword_events_touched"] += sum(any(u["start"] < e["songEnd"] and u["end"] > e["songStart"] for u in spans) for e in nonword)
        miss = [e for e in ann["events"] if e["source"] in ("lead", "both") and e["kind"] == "word"
                and not any(w["start"] < e["songEnd"] and w["end"] > e["songStart"] for w in M3[k])]
        sp["words_without_M3_word"] += len(miss)
        sp["words_without_M3_word_touched"] += sum(any(u["start"] < e["songEnd"] and u["end"] > e["songStart"] for u in spans) for e in miss)
        (args.out / f"{k}-timeline.json").write_text(json.dumps({"excerpt": k, "clock": "master seconds / 48 kHz samples",
                                                                "regions": tl}, indent=1, default=float))
    (args.out / "detector-report.json").write_text(json.dumps(report, indent=1, default=float))
    print(json.dumps(report["unexplained"], indent=1))
    print(json.dumps(report["auc"], indent=1))
    for nm in dets:
        for split in ("development", "evaluation"):
            a = report["events"][nm][split]
            print(f"{nm:13} {split[:4]}", {c: v["rate"] for c, v in a.items()})


if __name__ == "__main__":
    main()
