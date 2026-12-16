"""E6g: what the recognisers and the event detector do on the controlled fixtures.

Per fixture event (lead lane, kinds word / partial / repeat / vocalise / unvoiced, plus backing words):
  ctc_emits      the music model's greedy decoding emits at least one character inside the event
  nonblank_mass  mean (1 - P(blank) - P(separator)) over the event's frames
  vad            mean VAD-head probability; voicing = mean voicing-head logit > 0
  detected       the development-fitted acoustic event detector (e6_events, frozen coefficients) covers
                 at least half of the event, using the same lyric-independent frame features
Leakage fixture: whether the leaked backing stem would be reported as a separate vocal event by
the detector, and the E6f reconciliation cues for it.  Boundaries marked "synthesis" come from Piper's
schedule; only "edit" boundaries are exact.  Fixtures are technical tests, not evidence about singing.
"""

import argparse
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e5_recover  # noqa: E402
import e6_events as E  # noqa: E402
import e6_features as F  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--fixtures", type=Path, required=True)
    ap.add_argument("--heads", type=Path, required=True, help="e6_infer --hidden outputs <fixture>-<stem>.npz")
    ap.add_argument("--detector", type=Path, required=True, help="detector-model.json from e6_events")
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    det = json.loads(args.detector.read_text())
    rows = []
    for d in sorted(args.fixtures.iterdir()):
        fx = json.loads((d / "fixture.json").read_text())
        sr = fx["sampleRate"]
        z = np.load(args.heads / f"{d.name}-master.npz")
        m = json.loads(str(z["meta"]))
        P = np.exp(z["logprobs"].astype(np.float32))
        tf = 0.01 + np.arange(len(P)) * 0.02
        nb = 1 - P[:, m["blank"]] - P[:, m["separator"]]
        vad = 1 / (1 + np.exp(-z["vad"]))
        G = e5_recover.greedy_words(args.heads / f"{d.name}-master.npz")
        feats = {s: F.load_cache(args.cache, d.name, s, d / f"{s}.wav", 0.0) for s in ("lead", "master", "backing")}
        t = np.arange(0, fx["samples"] / sr, 0.01)
        it = lambda f, cfg, nm: np.interp(t, f[cfg]["t"], np.nan_to_num(f[cfg][nm]))
        cols = {f"lead_{nm}": it(feats["lead"], "10", nm) for nm in ("rms", "low", "high", "flat", "flux")}
        cols["lead_hilo"] = cols["lead_high"] - cols["lead_low"]
        cols["back_rms"] = it(feats["backing"], "10", "rms")
        E.relative_levels(cols)
        cols["master_minus_lead"] = it(feats["master"], "10", "rms") - cols["lead_rms"]
        cols["voicing"] = it(feats["lead"], "pitch", "voicing")
        cols["ctc_nonblank"] = np.interp(t, tf, nb)
        cols["vad"] = np.interp(t, tf, vad)
        cols["ctc_voicing"] = np.interp(t, tf, z["voicing"])
        X = np.column_stack([cols[c] for c in det["features"]])
        s = 1 / (1 + np.exp(-(((X - det["mu"]) / det["sd"]) @ np.array(det["coef"]) + det["intercept"])))
        active = s >= det["threshold"]
        for e in fx["events"]:
            if e["kind"] in ("echo",):
                continue
            a, b = e["start"] / sr, e["end"] / sr
            fi = (tf >= a) & (tf < b)
            ti = (t >= a) & (t < b)
            emits = any(w["start"] < b and w["end"] > a for w in G)
            rows.append({"fixture": d.name, "kind": e["kind"], "lane": e["lane"], "text": e["text"],
                         "start_s": round(a, 3), "end_s": round(b, 3), "boundary": e["boundary"],
                         "ctc_emits": emits, "ctc_text": " ".join(w["text"] for w in G if w["start"] < b and w["end"] > a),
                         "nonblank_mass": float(nb[fi].mean()) if fi.any() else None,
                         "vad": float(vad[fi].mean()) if fi.any() else None,
                         "voicing_head": float((z["voicing"][fi] > 0).mean()) if fi.any() else None,
                         "detected": float(active[ti].mean()) >= 0.5 if ti.any() else None})
        # silence check: frames outside every lead and backing event
        inside = np.zeros(len(t), bool)
        for e in fx["events"]:
            inside |= (t >= e["start"] / sr - 0.05) & (t < e["end"] / sr + 0.05)
        rows.append({"fixture": d.name, "kind": "no-voice", "lane": "-", "text": "", "detected_share": float(active[~inside].mean())
                     if (~inside).any() else None, "seconds": float((~inside).sum() * 0.01), "bed": fx["bed"]})
    summary = {}
    for r in rows:
        k = r["kind"] if r["lane"] != "backing" else f"backing-{r['kind']}"
        s = summary.setdefault(k, {"n": 0, "ctc_emits": 0, "detected": 0, "nonblank": [], "vad": []})
        s["n"] += 1
        if r["kind"] == "no-voice":
            s["nonblank"].append(r["detected_share"] or 0)
            continue
        s["ctc_emits"] += bool(r["ctc_emits"])
        s["detected"] += bool(r["detected"])
        s["nonblank"].append(r["nonblank_mass"] or 0)
        s["vad"].append(r["vad"] or 0)
    for s in summary.values():
        s["nonblank"] = round(float(np.mean(s["nonblank"])), 3) if s["nonblank"] else None
        s["vad"] = round(float(np.mean(s["vad"])), 3) if s["vad"] else None
    args.out.write_text(json.dumps({"summary": summary, "rows": rows}, indent=1))
    print(json.dumps(summary, indent=1))


if __name__ == "__main__":
    main()
