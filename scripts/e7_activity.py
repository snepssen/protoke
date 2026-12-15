"""E7e: why the E6 vocal-activity detector transfers poorly to Voice Forge speech, and what transfers.

Domains, scored separately (frame recall inside annotated/constructed lead events, false-alarm rate
in frames outside every event, event recall = events with >= 50 % of frames active):
  real-dev       E3 excerpts 01-05 (lead stem)            fitting allowed
  real-eval      E3 excerpts 06-08                        exploratory evaluation
  fx-speech      f11 speed takes, f14 Dutch / invented / scat, f03 repeated word
  fx-edited      f01, f02, f04, f05, f06, f07 (digital edits of speech)
  fx-processed   f08 sustained, f09 echo/reverb, f10 distortion, f12 leakage, f13 two voices
Fixtures are never used for fitting.

Detectors:
  E6           frozen E6 logistic model (relative levels + model-derived features)
  E6-acoustic  same form, refitted on real-dev with acoustic features only (no music-model inputs)
  local        acoustic logistic with every level feature made local: minus the rolling 10th percentile
               (noise floor) over 5 s, instead of minus the recording's 95th percentile
  fallback     deterministic: (lead level - local noise floor) > A dB and (voicing > 0.5 or
               high-minus-low band > B dB or flux above its local median); A, B fitted on real-dev
Diagnosis: standardised mean shift of every feature on active frames, fixtures versus real-dev.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import numpy as np
from scipy.ndimage import percentile_filter
from sklearn.linear_model import LogisticRegression

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e6_events as E  # noqa: E402

STEP = 0.01
ACOUSTIC = ["lead_rms", "lead_low", "lead_high", "lead_flat", "lead_flux", "lead_hilo", "voicing"]
DOMAINS = {"fx-speech": ("f11", "f14", "f03"), "fx-edited": ("f01", "f02", "f04", "f05", "f06", "f07"),
           "fx-processed": ("f08", "f09", "f10", "f12", "f13")}


def local_floor(x, seconds=5.0):
    n = max(3, int(seconds / STEP))
    return percentile_filter(x, 10, size=n, mode="nearest")


def add_local(cols):
    """Level above the local noise floor.  `_loc` uses the raw floor; `_locc` clamps the floor to at most
    60 dB below the recording's loud level, because digital silence has no meaningful floor."""
    for c in ("lead_rms", "lead_low", "lead_high"):
        fl = local_floor(cols[c + "_abs"])
        cols[c + "_loc"] = cols[c + "_abs"] - fl
        cols[c + "_locc"] = cols[c + "_abs"] - np.maximum(fl, np.percentile(cols[c + "_abs"], 95) - 60)


def real_table(k, ann, args):
    t, cols, y = E.frame_table(k, ann, args)
    lead = E.load_feats(args.cache, k, "lead")
    for nm in ("rms", "low", "high"):
        cols[f"lead_{nm}_abs"] = E.interp(lead["10__t"], lead[f"10__{nm}"], t)
    add_local(cols)
    ev = [(e["songStart"], e["songEnd"]) for e in ann["events"] if e["source"] in ("lead", "both")]
    gap = np.ones(len(t), bool)
    for a, b in [(e["songStart"], e["songEnd"]) for e in ann["events"]]:
        gap &= ~((t >= a - 0.05) & (t < b + 0.05))
    return t, cols, y, ev, gap


def fixture_table(d, args):
    fx = json.loads((d / "fixture.json").read_text())
    sr = fx["sampleRate"]
    z = np.load(args.fixture_heads / f"{d.name}-master.npz")
    m = json.loads(str(z["meta"]))
    P = np.exp(z["logprobs"].astype(np.float32))
    tf = 0.01 + np.arange(len(P)) * 0.02
    feats = {}
    for s in ("lead", "master", "backing"):
        q = np.load(args.fixture_cache / f"{d.name}-{s}.npz")
        feats[s] = {}
        for key in q.files:
            cfg, nm = key.split("__")
            feats[s].setdefault(cfg, {})[nm] = q[key]
    t = np.arange(0, fx["samples"] / sr, STEP)
    it = lambda f, cfg, nm: np.interp(t, f[cfg]["t"], np.nan_to_num(f[cfg][nm]))
    cols = {f"lead_{nm}": it(feats["lead"], "10", nm) for nm in ("rms", "low", "high", "flat", "flux")}
    for nm in ("rms", "low", "high"):
        cols[f"lead_{nm}_abs"] = cols[f"lead_{nm}"].copy()
    cols["lead_hilo"] = cols["lead_high"] - cols["lead_low"]
    cols["back_rms"] = it(feats["backing"], "10", "rms")
    E.relative_levels(cols)
    cols["master_minus_lead"] = it(feats["master"], "10", "rms") - cols["lead_rms"]
    cols["voicing"] = it(feats["lead"], "pitch", "voicing")
    cols["ctc_nonblank"] = np.interp(t, tf, 1 - P[:, m["blank"]] - P[:, m["separator"]])
    cols["vad"] = np.interp(t, tf, 1 / (1 + np.exp(-z["vad"])))
    cols["ctc_voicing"] = np.interp(t, tf, z["voicing"])
    add_local(cols)
    ev = [(e["start"] / sr, e["end"] / sr) for e in fx["events"] if e["lane"] == "lead" and e["kind"] != "echo"]
    y = np.zeros(len(t), bool)
    for a, b in ev:
        y |= (t >= a) & (t < b)
    gap = np.ones(len(t), bool)
    for e in fx["events"]:
        gap &= ~((t >= e["start"] / sr - 0.05) & (t < e["end"] / sr + 0.05))
    return t, cols, y, ev, gap


def metrics(t, active, y, ev, gap):
    er = [float(active[(t >= a) & (t < b)].mean()) >= 0.5 for a, b in ev if ((t >= a) & (t < b)).any()]
    return {"frame_recall": float(active[y].mean()) if y.any() else None,
            "false_alarm": float(active[gap].mean()) if gap.any() else None,
            "event_recall": float(np.mean(er)) if er else None, "n_events": len(er)}


def pool(rows):
    out = {}
    for key in ("frame_recall", "false_alarm", "event_recall"):
        w = [(r[key], r["_n_" + key]) for r in rows if r[key] is not None]
        out[key] = round(sum(a * b for a, b in w) / max(1, sum(b for _, b in w)), 3) if w else None
    out["n_events"] = sum(r["n_events"] for r in rows)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "cache", "grapheme", "heads", "fixtures", "fixture_heads", "fixture_cache", "detector", "out"):
        ap.add_argument(f"--{x.replace('_', '-')}", dest=x, type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    det = json.loads(args.detector.read_text())
    tables = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        tables[k] = real_table(k, json.loads(Path(f).read_text()), args)
    for d in sorted(args.fixtures.iterdir()):
        tables[d.name] = fixture_table(d, args)

    def dom(k):
        if k in e4.DEV:
            return "real-dev"
        if k in e4.HELD:
            return "real-eval"
        for nm, pre in DOMAINS.items():
            if k.startswith(pre):
                return nm
        return "fx-other"

    LOCAL = ["lead_rms_loc", "lead_low_loc", "lead_high_loc", "lead_flat", "lead_flux", "lead_hilo", "voicing"]
    dev_X = lambda feats: np.vstack([np.column_stack([tables[k][1][c] for c in feats]) for k in e4.DEV])
    dev_y = np.concatenate([tables[k][2] for k in e4.DEV])

    def fit_lr(feats):
        X = dev_X(feats)
        mu, sd = X.mean(0), X.std(0) + 1e-9
        lr = LogisticRegression(max_iter=2000, class_weight="balanced").fit((X - mu) / sd, dev_y)
        p = lr.predict_proba((X - mu) / sd)[:, 1]
        best = max(np.linspace(0.1, 0.9, 33), key=lambda th: (p[dev_y] >= th).mean() - (p[~dev_y] >= th).mean())
        return lambda c: lr.predict_proba((np.column_stack([c[f] for f in feats]) - mu) / sd)[:, 1] >= best

    def e6(c):
        X = np.column_stack([c[f] for f in det["features"]])
        return 1 / (1 + np.exp(-(((X - det["mu"]) / det["sd"]) @ np.array(det["coef"]) + det["intercept"]))) >= det["threshold"]

    def fallback_factory(A, B):
        def f(c):
            above = c["lead_rms_loc"] > A
            flux_hi = c["lead_flux"] > np.median(c["lead_flux"])
            return above & ((c["voicing"] > 0.5) | (c["lead_hilo"] > -B) | flux_hi)
        return f

    best = None
    for A in (6, 9, 12, 15, 18, 21, 24):
        for B in (5, 10, 15, 20):
            f = fallback_factory(A, B)
            tp = np.concatenate([f(tables[k][1])[tables[k][2]] for k in e4.DEV]).mean()
            fa = np.concatenate([f(tables[k][1])[tables[k][4]] for k in e4.DEV]).mean()
            if best is None or tp - fa > best[0]:
                best = (tp - fa, A, B)
    VOICE = ACOUSTIC + ["ctc_nonblank", "vad"]
    LOCALC = ["lead_rms_locc", "lead_low_locc", "lead_high_locc", "lead_flat", "lead_flux", "lead_hilo", "voicing", "ctc_nonblank", "vad"]
    detectors = {"E6": e6, "E6-acoustic": fit_lr(ACOUSTIC), "E6-voice": fit_lr(VOICE), "local": fit_lr(LOCAL),
                 "local-clamped": fit_lr(LOCALC), "fallback": fallback_factory(best[1], best[2])}
    rep = {"fallback_A_dB": best[1], "fallback_B_dB": best[2], "domains": {}, "per_item": {}}
    for name, fn in detectors.items():
        per = {}
        for k, (t, c, y, ev, gap) in tables.items():
            a = fn(c)
            r = metrics(t, a, y, ev, gap)
            r["_n_frame_recall"], r["_n_false_alarm"], r["_n_event_recall"] = int(y.sum()), int(gap.sum()), r["n_events"]
            per.setdefault(dom(k), []).append(r)
            rep["per_item"].setdefault(k, {})[name] = {x: v for x, v in r.items() if not x.startswith("_")}
        rep["domains"][name] = {d: pool(rs) for d, rs in per.items()}
    # diagnosis: feature shift on active frames, in units of real-dev standard deviation
    feats = det["features"] + ["lead_rms_loc", "lead_rms_abs"]
    shift = {}
    for d in ("real-eval", "fx-speech", "fx-edited", "fx-processed"):
        ks = [k for k in tables if dom(k) == d]
        for f in feats:
            ref = np.concatenate([tables[k][1][f][tables[k][2]] for k in e4.DEV])
            x = np.concatenate([tables[k][1][f][tables[k][2]] for k in ks])
            shift.setdefault(f, {})[d] = round(float((x.mean() - ref.mean()) / (ref.std() + 1e-9)), 2)
    rep["feature_shift_active_frames"] = shift
    (args.out / "activity-report.json").write_text(json.dumps(rep, indent=1, default=float))
    print(json.dumps({x: rep[x] for x in ("fallback_A_dB", "fallback_B_dB", "domains", "feature_shift_active_frames")}, indent=1))


if __name__ == "__main__":
    main()
