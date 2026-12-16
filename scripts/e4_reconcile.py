"""E4: offline multi-source reconciliation of performed words.

Stage ``observe`` cuts each annotated E3 excerpt (with padding) from the
master, the registered Suno lead and backing stems, and a separated vocal of
the master, transcribes each source independently with the production ASR
engine and stores the word observations on the master clock.

Stage ``score`` reconciles those observations into performed occurrences in
several ways and scores each against the human annotations, reporting the
development excerpts (01-05) and held-out excerpts (06-08) separately.

Nothing here is wired into production.  Originals are only read.
"""

import argparse
import difflib
import glob
import json
import os
from pathlib import Path
import sys
import time

import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parents[1]
PAD = 5.0
DEV, HELD = ("01", "02", "03", "04", "05"), ("06", "07", "08")
WORD_KINDS = ("word", "partial", "repeat")


def norm(text):
    return "".join(c for c in text.lower() if c.isalnum() or c == "'").strip("'")


def similar(a, b):
    a, b = norm(a), norm(b)
    if not a or not b:
        return False
    return a == b or difflib.SequenceMatcher(None, a, b).ratio() >= 0.75


def overlap(a, b):
    return min(a["end"], b["end"]) - max(a["start"], b["start"])


# ---------------------------------------------------------------- observe

def cut(path, start, duration, target):
    info = sf.info(str(path))
    first = max(0, int(round(start * info.samplerate)))
    audio, rate = sf.read(str(path), start=first, frames=int(round(duration * info.samplerate)),
                          dtype="float32", always_2d=True)
    sf.write(str(target), audio, rate, subtype="FLOAT")
    return first / info.samplerate


def observe(args):
    sys.path.insert(0, str(ROOT))
    import separate
    import transcribe
    for task in sorted(glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))):
        ann = json.loads(Path(task).read_text())
        excerpt = Path(task).parent.name
        out = args.output / f"{excerpt}.json"
        if out.exists():
            print(f"{excerpt}: cached", file=sys.stderr)
            continue
        work = args.work / excerpt
        work.mkdir(parents=True, exist_ok=True)
        begin = ann["start"] - PAD
        files, offsets = {}, {}
        for source in ("master", "lead", "backing"):
            files[source] = work / f"{source}.wav"
            offsets[source] = cut(ann["sources"][source]["path"], begin, ann["duration"] + 2 * PAD, files[source])
        t0 = time.time()
        vocal, _ = separate.separated_vocal(str(files["master"]), str(work / "separated"))
        files["separated"], offsets["separated"] = Path(vocal), offsets["master"]
        timing = {"separation_s": round(time.time() - t0, 1)}
        words = []
        for source in ("master", "separated", "lead", "backing"):
            t0 = time.time()
            for w in transcribe.transcribe(str(files[source]), "mlx-parakeet", ffmpeg=args.ffmpeg):
                s, e = w["start"] + offsets[source], w["end"] + offsets[source]
                if e > ann["start"] and s < ann["start"] + ann["duration"]:
                    words.append({"source": source, "text": w["text"].strip(), "start": round(s, 3), "end": round(e, 3)})
            timing[f"asr_{source}_s"] = round(time.time() - t0, 1)
        out.write_text(json.dumps({"excerpt": excerpt, "name": ann["name"], "start": ann["start"],
                                   "duration": ann["duration"], "separator": os.path.basename(vocal),
                                   "timing": timing, "words": words}, indent=1))
        print(f"{excerpt}: {len(words)} observations {timing}", file=sys.stderr)


# --------------------------------------------------------------- reference

def reference(ann):
    """Performed occurrences: same word at the same time in several lanes is one."""
    events = [dict(e, start=e["songStart"], end=e["songEnd"]) for e in ann["events"]
              if e["kind"] in WORD_KINDS and norm(e["text"])]
    events.sort(key=lambda e: (e["source"] != "lead", e["start"]))
    occ = []
    for e in events:
        hit = next((o for o in occ if similar(o["text"], e["text"]) and overlap(o, e) > 0
                    and e["source"] not in o["sources"]), None)
        if hit:
            hit["sources"].add(e["source"])
            hit["prefilled"] = hit["prefilled"] and e.get("prefilled", False)
            continue
        occ.append({"text": e["text"], "start": e["start"], "end": e["end"], "sources": {e["source"]},
                    "kind": e["kind"], "prefilled": bool(e.get("prefilled"))})
    return sorted(occ, key=lambda o: o["start"])


# ----------------------------------------------------------- reconciliation

def merge(primary, secondary, timing="primary"):
    """Fold secondary-source observations into primary ones when they are the same sung word."""
    occ = [dict(w, support=[w["source"]]) for w in primary]
    for w in secondary:
        hit = None
        best = 0.0
        for o in occ:
            if w["source"] in o["support"] or not similar(o["text"], w["text"]):
                continue
            ov = overlap(o, w)
            short = min(o["end"] - o["start"], w["end"] - w["start"]) or 1e-3
            if (ov / short >= 0.3 or abs(o["start"] - w["start"]) <= 0.15) and ov / short >= best:
                hit, best = o, ov / short
        if hit is None:
            occ.append(dict(w, support=[w["source"]]))
            continue
        hit["support"].append(w["source"])
        if timing == "earliest":
            hit["start"] = min(hit["start"], w["start"])
    return sorted(occ, key=lambda o: o["start"])


def systems(words, shift=0.0):
    by = {s: sorted([w for w in words if w["source"] == s], key=lambda w: w["start"])
          for s in ("master", "separated", "lead", "backing")}
    out = {
        "A master only": [dict(w) for w in by["master"]],
        "B separated (htdemucs)": [dict(w) for w in by["separated"]],
        "C Suno lead": [dict(w) for w in by["lead"]],
        "D naive union lead+backing": [dict(w) for w in by["lead"] + by["backing"]],
        "E reconciled lead+backing": merge(by["lead"], by["backing"]),
        "F reconciled lead+backing+master": merge(merge(by["lead"], by["backing"]), by["master"]),
        "G reconciled separated+master": merge(by["separated"], by["master"]),
        # Backing-only words kept only where no lead word is heard at that moment:
        # a differently-heard leak is dropped, a word over lead silence is kept.
        "H reconciled lead+backing, gap-gated": [
            o for o in merge(by["lead"], by["backing"])
            if o["support"] != ["backing"] or not any(overlap(o, w) > 0.05 for w in by["lead"])],
    }
    if shift:
        for name in list(out):
            out[name + f" shifted {shift * 1000:+.0f} ms"] = [
                dict(w, start=w["start"] + shift, end=w["end"] + shift) for w in out[name]]
    return out


# ------------------------------------------------------------------- score

def match(hyp, ref):
    pairs = []
    for i, h in enumerate(hyp):
        for j, r in enumerate(ref):
            if similar(h["text"], r["text"]) and (overlap(h, r) > 0 or abs(h["start"] - r["start"]) <= 0.5):
                pairs.append((abs(h["start"] - r["start"]), i, j))
    pairs.sort()
    used_h, used_r, m = set(), set(), {}
    for _, i, j in pairs:
        if i in used_h or j in used_r:
            continue
        used_h.add(i); used_r.add(j); m[i] = j
    return m


def score(hyp, ref, tol=0.1):
    m = match(hyp, ref)
    unmatched = [h for i, h in enumerate(hyp) if i not in m]
    dup = sum(1 for h in unmatched if any(similar(h["text"], ref[j]["text"]) and overlap(h, ref[j]) > 0
                                           for j in m.values()))
    on = np.array([hyp[i]["start"] - ref[j]["start"] for i, j in m.items()])
    off = np.array([hyp[i]["end"] - ref[j]["end"] for i, j in m.items()])
    bad = sum(1 for a, b in zip(on, off) if abs(a) > tol or abs(b) > tol)
    added = [j for j, r in enumerate(ref) if not r["prefilled"]]
    backonly = [j for j, r in enumerate(ref) if "lead" not in r["sources"] and "both" not in r["sources"]]
    found = set(m.values())
    return {"ref": len(ref), "hyp": len(hyp), "tp": len(m), "fp": len(unmatched), "dup": dup,
            "missed": len(ref) - len(m), "on": on, "off": off, "bad_timing": bad,
            "fix": (len(ref) - len(m)) + len(unmatched) + bad,
            "added_ref": len(added), "added_found": sum(1 for j in added if j in found),
            "back_ref": len(backonly), "back_found": sum(1 for j in backonly if j in found)}


def summarise(rows):
    keys = ("ref", "hyp", "tp", "fp", "dup", "missed", "bad_timing", "fix", "added_ref", "added_found",
            "back_ref", "back_found")
    tot = {k: sum(r[k] for r in rows) for k in keys}
    on = np.concatenate([r["on"] for r in rows]); off = np.concatenate([r["off"] for r in rows])
    tot["precision"] = tot["tp"] / max(tot["hyp"], 1)
    tot["recall"] = tot["tp"] / max(tot["ref"], 1)
    tot["on_bias_ms"] = 1000 * float(np.median(on)) if len(on) else None
    for name, v in (("on", np.abs(on)), ("off", np.abs(off))):
        tot[f"{name}_median_ms"] = 1000 * float(np.median(v)) if len(v) else None
        tot[f"{name}_p95_ms"] = 1000 * float(np.percentile(v, 95)) if len(v) else None
        tot[f"{name}_over_500ms"] = int((v > 0.5).sum())
    tot["on_within_100ms"] = float((np.abs(on) <= 0.1).mean()) if len(on) else None
    return tot


def run_score(args):
    anns = {Path(p).parent.name[:2]: json.loads(Path(p).read_text())
            for p in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    obs = {Path(p).stem[:2]: json.loads(Path(p).read_text()) for p in glob.glob(str(args.output / "0*.json"))}
    refs = {k: reference(a) for k, a in anns.items()}
    # Onset bias fitted on development excerpts only (reconciled lead+backing), then applied everywhere.
    fit = []
    for k in DEV:
        hyp = systems(obs[k]["words"])["E reconciled lead+backing"]
        m = match(hyp, refs[k])
        fit += [hyp[i]["start"] - refs[k][j]["start"] for i, j in m.items()]
    shift = -round(float(np.median(fit)), 3)
    results = {"shift_fitted_on_dev_s": shift, "splits": {}}
    for split, ids in (("development 01-05", DEV), ("held-out 06-08", HELD)):
        per = {}
        for k in ids:
            for name, hyp in systems(obs[k]["words"], shift).items():
                per.setdefault(name, []).append(score(hyp, refs[k]))
        results["splits"][split] = {name: summarise(rows) for name, rows in per.items()}
        results["splits"][split]["_per_excerpt_fix"] = {
            name: [r["fix"] for r in rows] for name, rows in per.items()}
    args.report.write_text(json.dumps(results, indent=1, default=float))
    for split, res in results["splits"].items():
        print(f"\n== {split}  (onset shift fitted on dev: {shift * 1000:+.0f} ms)")
        print(f"{'system':52} {'P':>5} {'R':>5} {'dup':>4} {'FP':>4} {'miss':>4} {'bad':>4} {'fix':>4}"
              f" {'bias':>5} {'on50':>4} {'on95':>4} {'off50':>5} {'<=100':>5} {'added':>7} {'back':>6}")
        for name, t in res.items():
            if name.startswith("_"):
                continue
            print(f"{name:52} {t['precision']:5.2f} {t['recall']:5.2f} {t['dup']:4} {t['fp']:4} {t['missed']:4}"
                  f" {t['bad_timing']:4} {t['fix']:4} {t['on_bias_ms']:+5.0f} {t['on_median_ms']:4.0f}"
                  f" {t['on_p95_ms']:4.0f} {t['off_median_ms']:5.0f} {t['on_within_100ms']:5.2f}"
                  f" {t['added_found']:3}/{t['added_ref']:<3} {t['back_found']:2}/{t['back_ref']:<3}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stage", choices=("observe", "score"))
    p.add_argument("--corpus", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True, help="directory of per-excerpt observations")
    p.add_argument("--work", type=Path, help="directory for padded cuts and separation (observe)")
    p.add_argument("--report", type=Path, help="JSON report path (score)")
    p.add_argument("--ffmpeg", default="ffmpeg")
    args = p.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    observe(args) if args.stage == "observe" else run_score(args)


if __name__ == "__main__":
    main()
