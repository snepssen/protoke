"""E6f: local reconciliation of backing-stem word observations with the lead timeline.

Candidates: music-model greedy words decoded from the backing stem (fp16 evidence from E5b), clipped to
the excerpt.  For each candidate, lyric-independent cues comparing the two stems over its interval:
  same_word_lead   an M3 lead word with the same normalised text overlaps it (or starts within 0.3 s)
  spec_corr        correlation of 40-band log-mel spectrograms of lead and backing (10 ms frames)
  level_diff_db    backing minus lead level
  pitch_cents      |median F0 difference| between the stems where both are voiced (pYIN)
  lead_active      share of frames where the lead stem is above -45 dBFS
  conf             mean max character probability of the candidate
Labels from the annotations (development only for fitting): a candidate that matches a reference word
sung on the backing lane only = independent; one that matches a lead or both-lane word = duplicate
observation; one that matches nothing = spurious.  The classifier is a small logistic regression;
its threshold is chosen on development by word fixes after inserting predicted independent words into M3.
Evaluation contains only 2 backing-only reference words, so counter-line recall cannot be established
there; it is reported only as a count.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import librosa
import numpy as np
import soundfile as sf
from sklearn.linear_model import LogisticRegression

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_recover  # noqa: E402
import e5_score  # noqa: E402

SR = 16000


def logmel(path):
    y, sr = sf.read(str(path), dtype="float32", always_2d=True)
    y = librosa.resample(y.mean(1), orig_sr=sr, target_sr=SR)
    M = librosa.power_to_db(librosa.feature.melspectrogram(y=y, sr=SR, n_fft=512, hop_length=160, n_mels=40) + 1e-10)
    rms = librosa.amplitude_to_db(librosa.feature.rms(y=y, frame_length=400, hop_length=160)[0] + 1e-9)
    return M, rms


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--cuts", type=Path, required=True)
    p.add_argument("--cache", type=Path, required=True)
    p.add_argument("--grapheme", type=Path, required=True)
    p.add_argument("--M3", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    anns = {Path(f).parent.name[:2]: json.loads(Path(f).read_text())
            for f in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    M3 = json.loads(args.M3.read_text())
    cands, refs = {}, {}
    for k, ann in sorted(anns.items()):
        refs[k] = e4.reference(ann)
        origin = ann["start"] - 5.0
        cut = next(args.cuts.glob(f"{k}*"))
        Ml, rl = logmel(cut / "lead.wav")
        Mb, rb = logmel(cut / "backing.wav")
        pl, pb = np.load(args.cache / f"{k}-lead.npz"), np.load(args.cache / f"{k}-backing.npz")
        G = [w for w in e5_recover.greedy_words(args.grapheme / f"{k}-backing-music-fp16.npz")
             if w["end"] > ann["start"] and w["start"] < ann["start"] + ann["duration"]]
        G = [dict(w, start=w["start"] - 0.066, end=w["end"] + 0.06) for w in G]  # E5 dev calibration
        res = e5_score.score(G, refs[k])
        lab = {}
        for i, j in res["pairs"]:
            r = refs[k][j]
            if res["classes"][j] in ("exact", "normalised", "similar"):
                lab[i] = "independent" if not ({"lead", "both"} & r["sources"]) else "duplicate"
        rows = []
        for i, w in enumerate(G):
            a, b = int((w["start"] - origin) * 100), int((w["end"] - origin) * 100)
            a, b = max(0, a), min(Ml.shape[1], max(b, a + 2))
            L, B = Ml[:, a:b].ravel(), Mb[:, a:b].ravel()
            corr = float(np.nan_to_num(np.corrcoef(L, B)[0, 1])) if L.size > 1 and L.std() > 0 and B.std() > 0 else 0.0
            ta, tb = w["start"], w["end"]
            mask = lambda z: (z["pitch__t"] >= ta) & (z["pitch__t"] < tb)
            fl, fb = pl["pitch__f0"][mask(pl)], pb["pitch__f0"][mask(pb)]
            n = min(len(fl), len(fb))
            both = (fl[:n] > 0) & (fb[:n] > 0)
            cents = float(np.median(np.abs(1200 * np.log2(fb[:n][both] / fl[:n][both])))) if both.sum() >= 3 else 600.0
            same = any(e4.norm(m["text"]) == e4.norm(w["text"]) and
                       (m["start"] < w["end"] and m["end"] > w["start"] or abs(m["start"] - w["start"]) < 0.3)
                       for m in M3[k])
            rows.append({"i": i, "text": w["text"], "start": w["start"], "end": w["end"], "label": lab.get(i, "spurious"),
                         "x": [float(same), corr, float(np.nan_to_num(np.mean(rb[a:b]) - np.mean(rl[a:b]))), min(np.nan_to_num(cents, nan=600.0), 600.0) / 100,
                               float(np.mean(rl[a:b] > -45)), w["conf"]]})
        cands[k] = rows
        print(k, {c: sum(r["label"] == c for r in rows) for c in ("independent", "duplicate", "spurious")}, file=sys.stderr)
    names = ["same_word_lead", "spec_corr", "level_diff_db", "pitch_100cents", "lead_active", "conf"]
    Xd = np.array([r["x"] for k in e4.DEV for r in cands[k]])
    yd = np.array([r["label"] == "independent" for k in e4.DEV for r in cands[k]])
    mu, sd = Xd.mean(0), Xd.std(0) + 1e-9
    clf = LogisticRegression(max_iter=2000, class_weight="balanced").fit((Xd - mu) / sd, yd)
    for k in cands:
        for r in cands[k]:
            r["p_independent"] = float(clf.predict_proba(((np.array(r["x"]) - mu) / sd)[None])[0, 1])

    def system(k, thr):
        add = [dict(text=r["text"], start=r["start"], end=r["end"], lane="backing", role="backing-insert")
               for r in cands[k] if r["p_independent"] >= thr]
        return sorted(M3[k] + add, key=lambda w: w["start"])

    def fixes(ids, thr):
        return sum(e5_score.score(system(k, thr), refs[k])["word_fix_100"] for k in ids)

    grid = [1.01] + sorted({round(r["p_independent"], 3) for k in e4.DEV for r in cands[k]})
    best = min(((fixes(e4.DEV, t), -t) for t in grid))
    thr = -best[1]
    report = {"features": names, "coef": dict(zip(names, map(float, clf.coef_[0]))), "threshold_dev": thr, "splits": {}}
    gaps = {"none": 1.01, "dev-chosen": thr}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        for nm, t in gaps.items():
            tot = {"word_fix_100": 0, "duplicate": 0, "insertion": 0, "backing_only_found": 0, "backing_only": 0,
                   "independent_candidates_kept": 0, "independent_candidates": 0, "duplicates_inserted": 0}
            for k in ids:
                s = e5_score.score(system(k, t), refs[k])
                tot["word_fix_100"] += s["word_fix_100"]; tot["duplicate"] += s["duplicate"]; tot["insertion"] += s["insertion"]
                found = {j for j, c in s["classes"].items() if c in ("exact", "normalised")}
                bo = [j for j, r in enumerate(refs[k]) if not ({"lead", "both"} & r["sources"])]
                tot["backing_only"] += len(bo); tot["backing_only_found"] += sum(j in found for j in bo)
                tot["independent_candidates"] += sum(r["label"] == "independent" for r in cands[k])
                tot["independent_candidates_kept"] += sum(r["label"] == "independent" and r["p_independent"] >= t for r in cands[k])
                tot["duplicates_inserted"] += sum(r["label"] == "duplicate" and r["p_independent"] >= t for r in cands[k])
            report["splits"].setdefault(split, {})[nm] = tot
    # simple single-cue rules for comparison (not fitted beyond development medians)
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        lab = [r for k in ids for r in cands[k]]
        for rule, f in (("level only: backing >= lead - 3 dB", lambda r: r["x"][2] >= -3),
                        ("no same word in lead", lambda r: r["x"][0] == 0),
                        ("spec corr < 0.7", lambda r: r["x"][1] < 0.7)):
            kept_i = sum(f(r) for r in lab if r["label"] == "independent")
            kept_d = sum(f(r) for r in lab if r["label"] == "duplicate")
            report.setdefault("single_cue", {}).setdefault(split, {})[rule] = {
                "independent_kept": kept_i, "independent": sum(r["label"] == "independent" for r in lab),
                "duplicates_kept": kept_d, "duplicates": sum(r["label"] == "duplicate" for r in lab)}
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "backing-report.json").write_text(json.dumps(report, indent=1))
    (args.out / "backing-candidates.json").write_text(json.dumps(cands))
    (args.out / "E6f_backing_inserted.json").write_text(json.dumps({k: system(k, thr) for k in anns}))
    print(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
