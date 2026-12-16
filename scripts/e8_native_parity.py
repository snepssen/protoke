"""E8: the native `protokealign perform` pass against the research configuration on the E3 excerpts.

Input per excerpt: the excerpt master cut (derived/e4/0X/master.wav, origin = annotation start - 5 s),
the same lyric-corrected lead Parakeet words the frozen E5 M3 used (with the -77 ms calibration undone,
because the native pass applies it), and the excerpt's written lyrics.  Output words are moved back to
song time and scored with the E5 scorer, next to the frozen research M3 timeline.

Differences that are expected and reported, not hidden: native decoding and resampling (AVAudioConverter
instead of soundfile/soxr), the native feature front end (checked against the publisher's golden data),
and the arbitration stage that research M3 did not have.
"""

import argparse
import glob
import json
from pathlib import Path
import resource
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402
import e5_score  # noqa: E402

SHIFT = -0.077


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for x in ("corpus", "cuts", "L", "m3", "align", "cli", "model_dir", "cache", "out"):
        ap.add_argument(f"--{x.replace('_', '-')}", dest=x, type=Path, required=True)
    ap.add_argument("--detector", type=Path)
    ap.add_argument("--rescore", action="store_true", help="score existing outputs without rerunning")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    L = json.loads(args.L.read_text())
    M3 = json.loads(args.m3.read_text())
    rows, native = {}, {}
    for f in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        k = Path(f).parent.name[:2]
        ann = json.loads(Path(f).read_text())
        origin = ann["start"] - 5
        cut = next(Path(p) for p in glob.glob(str(args.cuts / f"{k}-*" / "master.wav")))
        words = [{"text": w["text"], "start": w["start"] - SHIFT - origin, "end": w["end"] - SHIFT - origin} for w in L[k]]
        tr = args.out / f"{k}-transcript.json"
        tr.write_text(json.dumps(words))
        lyr = args.out / f"{k}-lyrics.txt"
        lyr.write_text(" ".join(w["text"] for w in json.loads((args.align / k / "words.json").read_text())))
        out = args.out / f"{k}-performance.json"
        cmd = [str(args.cli), "perform", "--audio", str(cut), "--transcript", str(tr), "--lyrics", str(lyr),
               "--model-dir", str(args.model_dir), "--cache", str(args.cache), "--output", str(out)]
        if args.detector:
            cmd += ["--detector", str(args.detector)]
        t0 = time.time()
        peak = 0
        if not (args.rescore and out.exists()):
            r = subprocess.run(["/usr/bin/time", "-l"] + cmd, capture_output=True, text=True)
            if r.returncode:
                raise SystemExit(r.stderr[-3000:])
            peak = next((int(l.split()[0]) for l in r.stderr.splitlines() if "maximum resident set size" in l), 0)
        perf = json.loads(out.read_text())
        # same rule as the research M3: keep words overlapping the annotated excerpt (the cut has 5 s either side)
        a0, a1 = ann["start"], ann["start"] + ann["duration"]
        hyp = [dict(text=w["text"], start=w["start"] + origin, end=w["end"] + origin, source="lead",
                    timing=w["timing"]) for w in perf["words"] if w["end"] + origin > a0 and w["start"] + origin < a1]
        native[k] = hyp
        ref = e4.reference(ann)
        rows[k] = {"native": e5_score.score(hyp, ref), "research_M3": e5_score.score(M3[k], ref),
                   "seconds": round(time.time() - t0, 1), "peak_mb": round(peak / 2**20), "counts": perf["counts"],
                   "cost": perf["cost"], "activity": perf["activity"]}
        print(k, {s: rows[k][s]["word_fix_100"] for s in ("native", "research_M3")}, rows[k]["seconds"], "s",
              rows[k]["peak_mb"], "MB", file=sys.stderr)
    keys = ("word_fix_50", "word_fix_100", "word_fix_200", "occurrence_fix", "duplicate", "insertion")
    summary = {}
    for split, ids in (("development", e4.DEV), ("evaluation", e4.HELD)):
        summary[split] = {s: {x: sum(rows[k][s][x] for k in ids) for x in keys} for s in ("native", "research_M3")}
    rep = {"summary": summary, "per_excerpt": {k: {kk: (vv if kk not in ("native", "research_M3") else
                                                       {x: vv[x] for x in keys}) for kk, vv in v.items()} for k, v in rows.items()}}
    (args.out / "native-parity.json").write_text(json.dumps(rep, indent=1, default=float))
    (args.out / "native_word_timeline.json").write_text(json.dumps(native, indent=1, default=float))
    print(json.dumps(summary, indent=1))


if __name__ == "__main__":
    main()
