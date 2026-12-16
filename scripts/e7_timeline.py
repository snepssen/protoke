"""E7: acoustic performance timeline V2 and the analysis interface for a future creative director.

Writes, per excerpt, `<k>-performance.json` (schema protoke.acoustic-performance/2) and
`<k>-channels.npz` (continuous channels, float16, 10 ms), all on the master clock (seconds and
48 kHz samples), plus a combined word timeline `E7_word_timeline.json` and measurements:
  - channel stability (pitch jitter, octave jumps, level behaviour in annotated gaps, activity flicker)
  - temporal coverage of events
  - the presentation level chosen for each stretch (word / phrase / vocalisation; syllable disabled)
  - word scores of the combined E7 configuration against the frozen E6 timeline
and diagnostic PNGs of a successful and a failed repetition reconstruction.

Layers (never merged): channels (continuous evidence), vocal events (lyric-independent, from E6),
repetition groups (E7a anchored, two-representation agreement), words (linguistic layer with
provenance), presentation (a decision layer that can be recomputed without any inference).
Classification probabilities on events are heuristic and uncalibrated; they say so in the file.
"""

import argparse
import glob
import json
from pathlib import Path
import sys

import librosa
import numpy as np
import soundfile as sf
from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402
import e6_events as E  # noqa: E402

SR_MASTER = 48000
SCHEMA = "protoke.acoustic-performance/2"
PHRASE_DENSITY = 6.0  # words per second above which a stretch is shown phrase-level


class A:
    pass


def classify(r, words, groups, ch, t):
    i0, i1 = np.searchsorted(t, [r["start_s"], r["end_s"]])
    dur = r["end_s"] - r["start_s"]
    cov = sum(max(0, min(r["end_s"], w["end"]) - max(r["start_s"], w["start"])) for w in words) / max(dur, 1e-3)
    voi = float(np.mean(ch["lead_voicing"][i0:i1])) if i1 > i0 else 0
    hil = float(np.mean(ch["lead_brightness_db"][i0:i1])) if i1 > i0 else -30
    flux = float(np.mean(ch["lead_flux"][i0:i1])) if i1 > i0 else 0
    rep = any(g["start"] < r["end_s"] and g["end"] > r["start_s"] for g in groups)
    s = {"lexical": min(1.0, cov), "repeated_fragment": 0.6 if rep else 0.0,
         "sustained_vocalisation": 0.5 if dur > 0.8 and voi > 0.6 and flux < np.median(ch["lead_flux"]) else 0.0,
         "unvoiced_vocal_sound": 0.5 if voi < 0.2 and hil > -10 else 0.0}
    s["unidentified"] = max(0.0, 1.0 - max(s.values()))
    z = sum(s.values())
    return {k: round(v / z, 3) for k, v in s.items()}


def presentation(words, events):
    words = sorted(words, key=lambda w: w["start"])
    out = []
    for w in words:
        n = sum(1 for x in words if abs(x["start"] - w["start"]) <= 0.5)
        out.append({"word_id": w["id"], "level": "phrase" if n > PHRASE_DENSITY else "word",
                    "reason": "local density %.1f words/s" % n if n > PHRASE_DENSITY else "word timing"})
    for ev in events:
        for u in ev.get("unlabelled", []):
            out.append({"event_id": u["id"], "level": "vocalisation", "reason": "vocal activity without a linguistic interpretation"})
    return out


def png(path, wav, origin, a, b, ref_frags, det_frags, words, title):
    y, sr = sf.read(str(wav), dtype="float32", always_2d=True)
    y = y.mean(1)[int((a - origin) * sr):int((b - origin) * sr)]
    S = librosa.power_to_db(librosa.feature.melspectrogram(y=y, sr=sr, n_fft=1024, hop_length=int(sr * 0.005), n_mels=96), ref=np.max)
    S = np.clip((S + 70) / 70, 0, 1)[::-1]
    W_, H = 1400, 380
    img = Image.new("RGB", (W_, H + 120), (255, 255, 255))
    spec = Image.fromarray((255 * (1 - S)).astype(np.uint8)).resize((W_, H))
    img.paste(spec.convert("RGB"), (0, 0))
    d = ImageDraw.Draw(img)
    X = lambda s: int((s - a) / (b - a) * W_)
    for s0, s1 in ref_frags:
        d.rectangle([X(s0), H + 8, X(s1), H + 30], outline=(0, 120, 60), width=2)
    for s0, s1 in det_frags:
        d.rectangle([X(s0), H + 40, X(s1), H + 62], outline=(220, 110, 0), width=2)
        d.line([X(s0), 0, X(s0), H], fill=(220, 110, 0), width=1)
    for w in words:
        if a <= w["start"] <= b:
            d.text((X(w["start"]) + 2, H + 72), w["text"][:12], fill=(0, 0, 0))
    d.text((6, H + 96), title + "   green: annotated fragments   orange: detected fragments   text: annotated words", fill=(0, 0, 0))
    img.save(path)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "cache", "grapheme", "heads", "events", "cuts", "e6", "reconstruct", "backing", "repeats", "detector", "out"):
        ap.add_argument(f"--{x}", type=Path, required=True)
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    W6 = json.loads(args.e6.read_text())
    rec = json.loads(args.reconstruct.read_text())
    bk = json.loads(args.backing.read_text())
    reps = json.loads(args.repeats.read_text())
    det = json.loads(args.detector.read_text())
    combined, stab, scores, cover = {}, {}, {}, {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        ann = json.loads(Path(f).read_text())
        add_rec = [w for w in rec[k]["words"] if w.get("timing") == "lyric-reconstruction"]
        add_bk = [w for w in bk[k] if w.get("timing") == "backing-counterline"]
        words = sorted(W6[k] + add_rec + add_bk, key=lambda w: w["start"])
        for i, w in enumerate(words):
            w["id"] = f"{k}:word:{int(round(w['start'] * SR_MASTER))}:{i}"
            w["start_sample"], w["end_sample"] = int(round(w["start"] * SR_MASTER)), int(round(w["end"] * SR_MASTER))
            w.setdefault("timing", "E6")
        combined[k] = words
        # channels
        a = A(); a.cache, a.grapheme, a.heads = args.cache, args.grapheme, args.heads
        t, cols, y = E.frame_table(k, ann, a)
        X = np.column_stack([cols[c] for c in det["features"]])
        p_act = 1 / (1 + np.exp(-(((X - det["mu"]) / det["sd"]) @ np.array(det["coef"]) + det["intercept"])))
        lead, back = E.load_feats(args.cache, k, "lead"), E.load_feats(args.cache, k, "backing")
        it = lambda z, key: E.interp(z[key.split("|")[0]], z[key.split("|")[1]], t)
        ch = {"lead_level_db": cols["lead_rms"], "backing_level_db": cols["back_rms"],
              "lead_brightness_db": cols["lead_hilo"], "lead_flux": cols["lead_flux"],
              "lead_flatness_db": cols["lead_flat"], "lead_voicing": cols["voicing"],
              "lead_f0_hz": it(lead, "pitch__t|pitch__f0"), "backing_f0_hz": it(back, "pitch__t|pitch__f0"),
              "backing_voicing": it(back, "pitch__t|pitch__voicing"), "vocal_activity_p": p_act}
        np.savez_compressed(args.out / f"{k}-channels.npz", t=t.astype(np.float64), **{n: v.astype(np.float16) for n, v in ch.items()})
        prov = {"lead_level_db": "80 Hz-24 kHz power, 10 ms hop / 25 ms window, dB relative to the 95th percentile of the lead level",
                "backing_level_db": "same, backing stem, relative to the lead reference",
                "lead_brightness_db": "4-12 kHz minus 80-1000 Hz band level (dB)", "lead_flux": "mean positive log-spectral change",
                "lead_flatness_db": "spectral flatness (dB)", "lead_voicing": "pYIN voiced probability (16 kHz, 10 ms)",
                "lead_f0_hz": "pYIN F0, 0 where unvoiced", "backing_f0_hz": "pYIN F0, backing stem", "backing_voicing": "pYIN, backing stem",
                "vocal_activity_p": "E6 logistic activity model (Suno-like separated stems only; see E7e)"}
        # events
        ev6 = json.loads((args.events / f"{k}-timeline.json").read_text())
        groups = []
        for gi, r in enumerate(reps.get(k, {}).get("runs", [])):
            groups.append({"id": f"{k}:repeat:{gi}", "start": r["start"], "end": r["end"], "anchor_word": r["anchor"],
                           "count": r["count"], "fragments": r["fragments"], "class": r["class"],
                           "method": "E7a anchored template match, log-mel and hidden-state agreement"})
        events = []
        for r in ev6["regions"]:
            i0, i1 = np.searchsorted(t, [r["start_s"], r["end_s"]])
            f0 = ch["lead_f0_hz"][i0:i1]
            f0v = f0[f0 > 0]
            ev = {"id": r["id"], "start_s": r["start_s"], "end_s": r["end_s"], "start_sample": r["start_sample"], "end_sample": r["end_sample"],
                  "boundary_uncertainty_s": r["boundary_uncertainty_s"], "detection_confidence": r["event_confidence"],
                  "streams": r["streams"], "voiced_intervals": [s for s in r["segments"] if s["type"] == "voiced"],
                  "unvoiced_intervals": [s for s in r["segments"] if s["type"] == "unvoiced"],
                  "pitch": {"median_hz": float(np.median(f0v)) if len(f0v) else None,
                            "range_semitones": float(12 * np.log2(np.percentile(f0v, 95) / np.percentile(f0v, 5))) if len(f0v) > 3 else None,
                            "movement_semitones_per_s": float(np.mean(np.abs(np.diff(12 * np.log2(f0v)))) / 0.01) if len(f0v) > 3 else None},
                  "brightness_db_mean": float(np.mean(ch["lead_brightness_db"][i0:i1])) if i1 > i0 else None,
                  "flux_mean": float(np.mean(ch["lead_flux"][i0:i1])) if i1 > i0 else None,
                  "articulation_onsets": r["articulation_onsets"], "nucleus_candidates": r["nucleus_candidates"],
                  "repetition_groups": [g["id"] for g in groups if g["start"] < r["end_s"] and g["end"] > r["start_s"]],
                  "linked_words": [w["id"] for w in words if w["start"] < r["end_s"] and w["end"] > r["start_s"]],
                  "classification": classify(r, words, groups, ch, t), "classification_note": "heuristic, uncalibrated",
                  "unlabelled": [{"id": f"{r['id']}:u{j}", "start_s": u["start"], "end_s": u["end"]} for j, u in enumerate(r["unexplained_spans"])],
                  "provenance": {"detector": "E6 activity model", "features": "e6_features cache", "pitch": "pYIN"}}
            events.append(ev)
        pres = presentation(words, events)
        doc = {"schema": SCHEMA, "excerpt": k, "clock": {"unit": "master seconds", "sample_rate": SR_MASTER, "origin_s": 0.0},
               "analysis": {"word_timeline": "E6 frozen + E7b lyric reconstruction + E7f counter-lines", "channels_file": f"{k}-channels.npz",
                            "channel_hop_s": 0.01, "channel_provenance": prov, "inference_free_recompute": [
                                "presentation", "visual intensity", "aesthetic", "randomisation seed"]},
               "words": [{x: w[x] for x in ("id", "text", "start", "end", "start_sample", "end_sample", "source", "timing") if x in w} for w in words],
               "events": events, "repetition_groups": groups, "presentation": pres,
               "presentation_rules": {"syllable": "disabled: E7c counters do not beat always-one", "phrase_density_words_per_s": PHRASE_DENSITY}}
        (args.out / f"{k}-performance.json").write_text(json.dumps(doc, indent=1, default=float))
        # measurements
        lv = ch["lead_voicing"] > 0.5
        f0 = ch["lead_f0_hz"]
        both = lv[1:] & lv[:-1] & (f0[1:] > 0) & (f0[:-1] > 0)
        jump = np.abs(12 * np.log2(f0[1:][both] / f0[:-1][both]))
        gaps = np.ones(len(t), bool)
        for e in ann["events"]:
            gaps &= ~((t >= e["songStart"] - 0.05) & (t < e["songEnd"] + 0.05))
        act = p_act >= det["threshold"]
        stab[k] = {"pitch_step_semitones_median": float(np.median(jump)) if len(jump) else None,
                   "octave_jumps_per_min": float((jump > 9).sum() / (len(t) * 0.01 / 60)),
                   "lead_level_db_in_gaps_median": float(np.median(ch["lead_level_db"][gaps])) if gaps.any() else None,
                   "lead_level_db_in_singing_median": float(np.median(ch["lead_level_db"][y])),
                   "activity_flips_per_s": float(np.abs(np.diff(act.astype(int))).sum() / (len(t) * 0.01)),
                   "activity_flips_per_s_smoothed_80ms": float(np.abs(np.diff((np.convolve(act, np.ones(8) / 8, "same") > 0.5).astype(int))).sum() / (len(t) * 0.01))}
        evmask = np.zeros(len(t), bool)
        for ev in events:
            evmask |= (t >= ev["start_s"]) & (t < ev["end_s"])
        wmask = np.zeros(len(t), bool)
        for w in words:
            wmask |= (t >= w["start"]) & (t < w["end"])
        cover[k] = {"sung_frames_in_events": float(evmask[y].mean()), "sung_frames_in_words": float(wmask[y].mean()),
                    "sung_frames_in_either": float((evmask | wmask)[y].mean()), "gap_frames_in_events": float(evmask[gaps].mean()) if gaps.any() else None,
                    "presentation_counts": {lv_: sum(p["level"] == lv_ for p in pres) for lv_ in ("word", "phrase", "vocalisation")}}
        ref = e4.reference(ann)
        scores[k] = {"E6": e5_score.score(W6[k], ref), "E7": e5_score.score(words, ref)}
    keys = ("word_fix_50", "word_fix_100", "word_fix_200", "occurrence_fix", "duplicate", "insertion")
    summary = {}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        for sysname in ("E6", "E7"):
            summary.setdefault(split, {})[sysname] = {x: sum(scores[k][sysname][x] for k in ids) for x in keys}
        # timing errors beyond 20 / 500 ms from matched pairs, onset
        for sysname in ("E6", "E7"):
            on = np.concatenate([np.abs(np.asarray(scores[k][sysname]["on"], float)) for k in ids])
            summary[split][sysname].update({"onset_over_20ms": int((on > 0.02).sum()), "onset_over_500ms": int((on > 0.5).sum()),
                                            "onset_p95_ms": float(np.percentile(on, 95) * 1000), "matched": int(len(on))})
    (args.out / "E7_word_timeline.json").write_text(json.dumps(combined, indent=1, default=float))
    (args.out / "timeline-report.json").write_text(json.dumps({"scores": summary, "stability": stab, "coverage": cover}, indent=1, default=float))
    # diagnostic plots
    plots = args.out.parent / "plots"
    plots.mkdir(exist_ok=True)
    for k, a0, b0, title in (("01", 194.6, 202.8, "01 Maybe One More: 'tat' and 'BOOM' runs (detected)"),
                             ("07", 35.6, 37.6, "07 Single File: 'c c c cl Clocked' stutter (missed)"),
                             ("07", 58.6, 64.0, "07 Single File: scat (missed, kept as unlabelled vocal activity)")):
        ann = json.loads(Path(glob.glob(str(args.corpus / f"{k}*" / "*.annotations.json"))[0]).read_text())
        ref_fr = [(e["songStart"], e["songEnd"]) for e in ann["events"] if e["source"] in ("lead", "both") and a0 <= e["songStart"] <= b0]
        det_fr = [tuple(f) for r in reps.get(k, {}).get("runs", []) for f in r["fragments"] if a0 <= f[0] <= b0]
        cut = next(args.cuts.glob(f"{k}*"))
        png(plots / f"{k}-{int(a0)}-repetition.png", cut / "lead.wav", ann["start"] - 5.0, a0, b0, ref_fr, det_fr,
            [{"text": e["text"], "start": e["songStart"]} for e in ann["events"] if e["source"] in ("lead", "both")], title)
    print(json.dumps({"scores": summary, "stability": stab, "coverage": cover}, indent=1, default=float))


if __name__ == "__main__":
    main()
