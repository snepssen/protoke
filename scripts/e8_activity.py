"""E8b: production vocal-activity detector on native channels, with the recording-domain switch.

Features come from `protokealign channels` (the same native code the app runs), on one vocal source plus
the master.  Production has no backing stem and no music-model hidden-state heads, so the E6 model's
`back_rms`, `vad` and `ctc_voicing` are unavailable; the production model uses level, band levels,
flatness, flux, high-minus-low, YIN voicing, master-minus-vocal and the music model's non-blank mass.

Fit: logistic regression on development excerpts 01-05 (lead stem as the vocal source, label = frames
inside annotated lead/both events, inside the annotated window).  Threshold: maximises frame F1 on
development.  The dry-floor switch value is chosen on development data only, where it must route every
development excerpt to the model (all are Suno stems).  Evaluation:
  real-dev / real-eval      lead stem as the vocal source
  real-sep-dev / -eval      Protoke's own separation (htdemucs) as the vocal source (production path)
  fixtures                  Voice Forge speech, edited and processed takes (never fitted)
Reported per detector (model, fallback, switched) and per domain.  Weights are written to
macos/Sources/ProtokePerformance/ActivityWeights.swift.
"""

import argparse
import glob
import json
from pathlib import Path
import subprocess
import sys

import numpy as np
from sklearn.linear_model import LogisticRegression

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

FEATURES = ["level", "low", "high", "flatness", "flux", "hilo", "voicing", "masterMinusVocal", "nonBlank"]


def channels(cli, master, stem, model_dir, cache, out):
    if not out.exists():
        cmd = [str(cli), "channels", "--audio", str(master), "--output", str(out), "--model-dir", str(model_dir),
               "--cache", str(cache), "--memory", "standard"]
        if stem:
            cmd += ["--stem", str(stem)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(r.stderr[-2000:])
    c = json.loads(out.read_text())
    return {k: np.array(v, dtype=np.float64) if isinstance(v, list) else v for k, v in c.items()}


def table(c):
    loud = np.percentile(c["level"], 95)
    cols = {"level": c["level"] - loud, "low": c["low"] - loud, "high": c["high"] - loud, "flatness": c["flatness"],
            "flux": c["flux"], "hilo": c["high"] - c["low"], "voicing": c["voicing"],
            "masterMinusVocal": c["masterLevel"] - c["level"], "nonBlank": c["nonBlank"]}
    # accompaniment statistic: how much louder the master is than the vocal source where the voice is loud
    loudish = c["level"] > np.percentile(c["level"], 50)
    accompaniment = float(np.median((c["masterLevel"] - c["level"])[loudish]))
    return np.stack([cols[f] for f in FEATURES], 1), accompaniment


def fallback(c, A=6.0, B=-20.0):
    lvl = c["level"]
    n = len(lvl)
    win = int(5.0 / c["hop"])
    anchors = list(range(0, n, 25)) + [n - 1]
    vals = [np.percentile(lvl[max(0, i - win // 2):min(n, i + win // 2 + 1)], 10) for i in anchors]
    local = np.interp(np.arange(n), anchors, vals)
    flux_med = np.percentile(c["flux"], 50)
    return ((lvl - local) > A) & ((c["voicing"] > 0.5) | ((c["high"] - c["low"]) > B) | (c["flux"] > flux_med))


def min_region(active, frames=8):
    a = active.copy()
    i = 0
    while i < len(a):
        if not a[i]:
            i += 1
            continue
        j = i
        while j < len(a) and a[j]:
            j += 1
        if j - i < frames:
            a[i:j] = False
        i = j
    return a


def metrics(active, y, events, t, gap):
    er = [float(active[(t >= a) & (t < b)].mean()) >= 0.5 for a, b in events if ((t >= a) & (t < b)).any()]
    return {"frame_recall": round(float(active[y].mean()), 3) if y.any() else None,
            "false_alarm": round(float(active[gap].mean()), 3) if gap.any() else None,
            "event_recall": round(float(np.mean(er)), 3) if er else None, "n_events": len(er)}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "cuts", "fixtures", "cli", "model_dir", "cache", "work", "weights", "out"):
        ap.add_argument(f"--{x.replace('_', '-')}", dest=x, type=Path, required=True)
    args = ap.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    items = {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        ann = json.loads(Path(f).read_text())
        origin = ann["start"] - 5
        d = next(Path(p) for p in glob.glob(str(args.cuts / f"{k}-*")))
        sep = next(iter(sorted((d / "separated").glob("*.wav"))), None)
        for kind, stem in (("lead", d / "lead.wav"), ("sep", sep)):
            if stem is None:
                continue
            c = channels(args.cli, d / "master.wav", stem, args.model_dir, args.cache, args.work / f"{k}-{kind}.json")
            t = origin + c["origin"] + np.arange(len(c["level"])) * c["hop"]
            keep = (t >= ann["start"]) & (t < ann["start"] + ann["duration"])
            y = np.zeros(len(t), bool)
            ev = []
            for e in ann["events"]:
                if e["source"] in ("lead", "both"):
                    y |= (t >= e["songStart"]) & (t < e["songEnd"])
                    ev.append((e["songStart"], e["songEnd"]))
            gap = keep.copy()
            for e in ann["events"]:
                gap &= ~((t >= e["songStart"] - 0.05) & (t < e["songEnd"] + 0.05))
            X, floor = table(c)
            items[f"{k}-{kind}"] = dict(k=k, kind=kind, c=c, X=X, floor=floor, t=t, keep=keep, y=y & keep, ev=ev, gap=gap)
    for d in sorted(args.fixtures.iterdir()):
        fx = json.loads((d / "fixture.json").read_text())
        sr = fx["sampleRate"]
        c = channels(args.cli, d / "master.wav", d / "lead.wav", args.model_dir, args.cache, args.work / f"{d.name}.json")
        t = c["origin"] + np.arange(len(c["level"])) * c["hop"]
        ev = [(e["start"] / sr, e["end"] / sr) for e in fx["events"] if e["lane"] == "lead" and e["kind"] != "echo"]
        y = np.zeros(len(t), bool)
        for a, b in ev:
            y |= (t >= a) & (t < b)
        gap = np.ones(len(t), bool)
        for e in fx["events"]:
            gap &= ~((t >= e["start"] / sr - 0.05) & (t < e["end"] / sr + 0.05))
        X, floor = table(c)
        items[d.name] = dict(k=d.name, kind="fixture", c=c, X=X, floor=floor, t=t, keep=np.ones(len(t), bool), y=y, ev=ev, gap=gap)
    dev = [v for v in items.values() if v["kind"] == "lead" and v["k"] in e4.DEV]
    X = np.concatenate([v["X"][v["keep"]] for v in dev])
    Y = np.concatenate([v["y"][v["keep"]] for v in dev])
    mu, sd = X.mean(0), X.std(0) + 1e-9
    clf = LogisticRegression(max_iter=2000, C=1.0).fit((X - mu) / sd, Y)
    # threshold: Youden's J on development (recall inside events minus false alarms in annotated gaps)
    G = np.concatenate([v["gap"][v["keep"]] for v in dev])
    P = clf.predict_proba((X - mu) / sd)[:, 1]
    best = max(np.arange(0.2, 0.96, 0.02), key=lambda th: (P[Y] >= th).mean() - (P[G] >= th).mean())
    # switch: a recording whose master is barely louder than its vocal source has no accompaniment (dry
    # speech or an a-cappella take) and goes to the deterministic rule; 6 dB is set a priori (development
    # holds only songs, fixtures are never fitted). A quiet-floor switch was tried first and misrouted
    # development Suno stems with digital silence (02-lead floor -123 dB).
    dry = 6.0
    print("dev accompaniment", sorted(round(v["floor"], 1) for v in dev), "threshold", round(float(best), 2), file=sys.stderr)
    for name, v in items.items():
        p = clf.predict_proba((v["X"] - mu) / sd)[:, 1]
        model = min_region(p >= best)
        fb = min_region(fallback(v["c"]))
        v["det"] = {"model": model, "fallback": fb, "switched": fb if v["floor"] < dry else model}
        v["route"] = "fallback" if v["floor"] < dry else "model"
    domains = {"real-dev": lambda v: v["kind"] == "lead" and v["k"] in e4.DEV,
               "real-eval": lambda v: v["kind"] == "lead" and v["k"] in e4.HELD,
               "real-sep-dev": lambda v: v["kind"] == "sep" and v["k"] in e4.DEV,
               "real-sep-eval": lambda v: v["kind"] == "sep" and v["k"] in e4.HELD,
               "fx-speech": lambda v: v["k"].startswith(("f11", "f14", "f03")),
               "fx-edited": lambda v: v["k"].startswith(("f01", "f02", "f04", "f05", "f06", "f07")),
               "fx-processed": lambda v: v["k"].startswith(("f08", "f09", "f10", "f12", "f13"))}
    report = {"features": FEATURES, "threshold": round(float(best), 3), "accompaniment_switch_db": dry, "fitted_on": list(e4.DEV),
              "domains": {}, "routes": {n: {"accompaniment_db": round(v["floor"], 1), "route": v["route"]} for n, v in items.items()}}
    for dom, sel in domains.items():
        vs = [v for v in items.values() if sel(v)]
        report["domains"][dom] = {}
        for det in ("model", "fallback", "switched"):
            act = np.concatenate([v["det"][det] for v in vs])
            y = np.concatenate([v["y"] for v in vs])
            gap = np.concatenate([v["gap"] for v in vs])
            t = np.concatenate([v["t"] for v in vs])
            er = []
            for v in vs:
                er += [float(v["det"][det][(v["t"] >= a) & (v["t"] < b)].mean()) >= 0.5 for a, b in v["ev"]
                       if ((v["t"] >= a) & (v["t"] < b)).any()]
            report["domains"][dom][det] = {"frame_recall": round(float(act[y].mean()), 3) if y.any() else None,
                                           "false_alarm": round(float(act[gap].mean()), 3) if gap.any() else None,
                                           "event_recall": round(float(np.mean(er)), 3) if er else None, "n_events": len(er)}
    args.out.write_text(json.dumps(report, indent=1))
    w = {f: float(c) for f, c in zip(FEATURES, clf.coef_[0])}
    m = {f: float(x) for f, x in zip(FEATURES, mu)}
    s = {f: float(x) for f, x in zip(FEATURES, sd)}
    fmt = lambda d: "[" + ", ".join(f'"{k}": {v!r}' for k, v in d.items()) + "]"
    args.weights.write_text(f"""// Generated by scripts/e8_activity.py: logistic regression on native channels of development
// excerpts 01-05 (Suno lead stem + master), threshold by Youden J on development. Do not edit by hand.
enum ActivityWeights {{
    static let fitted: ActivityDetector = {{
        var d = ActivityDetector(weights: {fmt(w)},
                                 mean: {fmt(m)},
                                 scale: {fmt(s)},
                                 intercept: {float(clf.intercept_[0])!r}, threshold: {float(best)!r},
                                 fitted: "E8b logistic, development 01-05, native channels")
        // E8b: neither tested switch statistic (quiet floor, accompaniment level) separates Suno stems
        // from dry speech fixtures, so the switch is disabled and the model runs on every recording.
        d.accompanimentSwitch = -1e9
        return d
    }}()
}}
""")
    for dom, v in report["domains"].items():
        print(dom, {d: (x["frame_recall"], x["false_alarm"], x["event_recall"]) for d, x in v.items()})


if __name__ == "__main__":
    main()
