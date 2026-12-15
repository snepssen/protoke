"""E7: run the frozen E7 configuration on a full song that played no part in development.

Customer-shaped path: master + written lyrics only (no Suno stems), so stem-dependent stages are
replaced or skipped, and every replacement is recorded in the output:
  vocals      Protoke's own separator (production default) stands in for the Suno lead stem
  L           Parakeet (MLX) on the separated vocals, -77 ms; the E5a lyric spelling correction is NOT
              run (it has no stand-alone entry point outside the annotated corpus)
  music       redbaty int8, master, 30 s windows / 2 s context / arena off (frozen)
  M3          onset retiming where both recognisers agree, Parakeet ends kept, gap inserts conf >= 0.7
  E7b         written words between anchors (frozen margin 1.5)
  E7f, E6f    skipped: no backing stem
  activity    E6 model needs Suno stems, so the E7e deterministic fallback runs on the separated vocals
  repeats     E7a anchored matching on fp32 hidden states of the separated vocals (frozen margins)
Nothing here is scored: there are no references.  Output is for listening, with timings, memory and
the parts of the song the system could not interpret.
"""

import argparse
import json
import os
from pathlib import Path
import re
import resource
import subprocess
import sys
import time

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import e4_reconcile as e4  # noqa: E402
import e5_oracle as O  # noqa: E402
import e5_recover  # noqa: E402
import e6_features as F  # noqa: E402
import e7_anchor_repeats as AR  # noqa: E402
import e7_reconstruct as RC  # noqa: E402
import e7_repeats as RP  # noqa: E402

ON, OFF, MC, L_SHIFT = -0.0657, 0.0612, 0.7, -0.077
PY = sys.executable


def lyrics_words(md):
    out = []
    for line in md.splitlines():
        if not line.strip() or line.strip().startswith("[") or line.startswith("#"):
            continue
        for w in re.findall(r"[\w'’-]+", line):
            if re.search(r"\w", w):
                out.append({"text": w})
    return out[1:] if out and out[0]["text"].lower() in md.splitlines()[0].lower() and len(md.splitlines()[0].split()) <= 4 else out


def infer(audio, precision, out, hidden):
    cmd = [PY, "-I", str(HERE / "e6_infer.py"), "one", "--audio", str(audio), "--precision", precision, "--window", "30",
           "--ctx", "2", "--arena", "off", "--out", str(out), "--source", "fresh"]
    if hidden:
        cmd += ["--hidden", "--save-hidden"]
    t0 = time.time()
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(r.stderr[-2000:])
    line = [l for l in r.stdout.splitlines() if l.startswith("{")]
    return {"seconds": round(time.time() - t0, 1), "report": json.loads(line[-1]) if line else None}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--audio", type=Path, required=True)
    ap.add_argument("--lyrics", type=Path, required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--work", type=Path, required=True)
    ap.add_argument("--vocal-cache", type=Path, required=True)
    args = ap.parse_args()
    import separate
    import transcribe
    W = args.work
    W.mkdir(parents=True, exist_ok=True)
    cost, notes = {}, []
    t0 = time.time()
    vocal, reused = separate.separated_vocal(str(args.audio), str(args.vocal_cache))
    cost["separation_s"] = round(time.time() - t0, 1)
    notes.append(f"separated vocals: {os.path.basename(vocal)} (reused: {reused})")
    t0 = time.time()
    raw = transcribe.transcribe(vocal, "mlx-parakeet", ffmpeg="/opt/homebrew/bin/ffmpeg")
    cost["parakeet_s"] = round(time.time() - t0, 1)
    L = [{"text": w["text"].strip(), "start": w["start"] + L_SHIFT, "end": w["end"] + L_SHIFT, "source": "lead"} for w in raw if w["text"].strip()]
    mus = W / "master-music-int8.npz"
    if not mus.exists():
        cost["music_int8_master"] = infer(args.audio, "int8", mus, False)
    hid = W / "vocals-music-fp32-hidden.npz"
    if not hid.exists():
        cost["music_fp32_hidden_vocals"] = infer(Path(vocal), "fp32", hid, True)
    # M3
    G = [dict(w, start=w["start"] + ON, end=w["end"] + OFF) for w in e5_recover.greedy_words(mus)]
    words, used = [], set()
    for w in L:
        best = None
        for i, g in enumerate(G):
            if i not in used and e4.norm(g["text"]) == e4.norm(w["text"]) and e4.overlap(g, w) > 0:
                if best is None or e4.overlap(g, w) > e4.overlap(G[best], w):
                    best = i
        if best is not None:
            used.add(best)
            words.append(dict(w, start=G[best]["start"], end=max(w["end"], G[best]["start"] + 0.04), timing="music-ctc"))
        else:
            words.append(dict(w, timing="parakeet"))
    ins = [dict(g, source="lead", timing="music-gap-insert") for g in G if g["conf"] >= MC and not any(e4.overlap(g, w) > 0 for w in L)]
    M3 = sorted(words + ins, key=lambda w: w["start"])
    # E7b
    t1 = time.time()
    lyr = lyrics_words(args.lyrics.read_text())
    z = np.load(mus, allow_pickle=False)
    m = json.loads(str(z["meta"]))
    st = O.Stream("music/master", z["logprobs"], m["frame0_master_s"] + 0.01, m["frame_hop_s"], m["labels"], m["blank"], m["separator"], "music")
    hyp, n_anchor = RC.hypotheses(args.name, M3, lyr, st, 0.0, 1e9)
    add = []
    for h in hyp:
        add += RC.place(st, h["interval"], h["words"], [l["text"] for l in lyr], 1.5)
    final = sorted(M3 + add, key=lambda w: w["start"])
    cost["reconstruction_s"] = round(time.time() - t1, 1)
    # activity: E7e fallback on separated vocals
    t1 = time.time()
    feats = F.compute(Path(vocal), 0.0)
    tt = feats["10"]["t"]
    lvl = feats["10"]["rms"] - np.percentile(feats["10"]["rms"], 95)
    from scipy.ndimage import percentile_filter
    loc = lvl - percentile_filter(lvl, 10, size=500, mode="nearest")
    voi = np.interp(tt, feats["pitch"]["t"], np.nan_to_num(feats["pitch"]["voicing"]))
    hilo = feats["10"]["hilo"]
    flux = feats["10"]["flux"]
    act = (loc > 6) & ((voi > 0.5) | (hilo > -20) | (flux > np.median(flux)))
    regs = []
    i = 0
    while i < len(act):
        if act[i]:
            j = i
            while j < len(act) and act[j]:
                j += 1
            if tt[j - 1] - tt[i] >= 0.08:
                regs.append((float(tt[i]), float(tt[j - 1] + 0.01)))
            i = j
        else:
            i += 1
    unexpl = []
    for a, b in regs:
        for u0, u1 in RC.uncovered(a, b, final, 0.25):
            unexpl.append({"start": u0, "end": u1})
    cost["features_activity_s"] = round(time.time() - t1, 1)
    # repetition
    t1 = time.time()
    sig = RP.Signal(Path(vocal), 0.0, hid)
    ch = AR.candidates(sig, final, "hidden", 0.0, 1e9)
    cl = AR.candidates(sig, final, "logmel", 0.0, 1e9)
    reps = AR.combine(final, ch, cl, 0.4, 0.3)
    cost["repetition_s"] = round(time.time() - t1, 1)
    cost["peak_rss_mb_this_process"] = round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20, 0)
    dense = []
    for w in final:
        n = sum(1 for x in final if abs(x["start"] - w["start"]) <= 0.5)
        if n > 6:
            dense.append(w["start"])
    out = {"song": args.name, "notes": notes + ["E5a lyric spelling correction not run", "E6f/E7f skipped (no backing stem)",
                                                "activity: E7e fallback (over-fires on Suno-like stems: 40 % false alarm in E7e)"],
           "cost": cost, "anchors": n_anchor, "hypothesis_intervals": len(hyp),
           "counts": {"parakeet_words": len(L), "music_retimed": sum(w.get("timing") == "music-ctc" for w in final),
                      "music_gap_inserts": len(ins), "reconstructed": len(add), "final_words": len(final),
                      "active_regions": len(regs), "active_seconds": round(sum(b - a for a, b in regs), 1),
                      "unexplained_spans": len(unexpl), "unexplained_seconds": round(sum(u["end"] - u["start"] for u in unexpl), 1),
                      "repetition_groups": len(reps), "phrase_level_words": len(dense)},
           "reconstructed_words": add, "repetition_groups": reps, "unexplained_spans": unexpl, "words": final}
    (W / "fresh-result.json").write_text(json.dumps(out, indent=1, default=float))
    print(json.dumps({x: out[x] for x in ("song", "notes", "cost", "anchors", "hypothesis_intervals", "counts")}, indent=1, default=float))


if __name__ == "__main__":
    main()
