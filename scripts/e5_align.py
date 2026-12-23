"""E5a: lyric-conditioned alignment experiments over lyrics-independent IPA evidence.

Stage ``prepare`` builds, per excerpt, the written-lyric span (located from ASR
only, never from annotations), eSpeak pronunciations, ASR anchor hints and the
ASR transcript on the evidence clock.
Stage ``baseline`` runs the existing native aligner (global, regional, hybrid).
Stage ``anchor`` runs the experimental anchor-constrained aligner (e5_anchor.py).
Every stage writes a system JSON {excerpt: [words on the master clock]} for e5_baseline.py.
"""

import argparse
import difflib
import glob
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e4_reconcile as e4  # noqa: E402

RATE = 16000
BIN = Path(__file__).resolve().parents[1] / "macos/dist/Protoke.app/Contents/MacOS/protokealign"


def lyric_lines(root, name):
    path = next(root.rglob(f"{name}.md"))
    lines = []
    for i, line in enumerate(path.read_text().splitlines()):
        s = line.strip().replace("*", "")
        if not s or s.startswith(("[", "#")) or (i == 0 and s.lower() == name.lower()):
            continue
        lines.append(s)
    return lines


def tokens(text):
    return [t for t in (e4.norm(w) for w in re.split(r"[\s\-—]+", text)) if t]


def locate(lines, asr_words):
    """Smallest run of whole lyric lines covering the ASR words' best match (ASR-only, no annotations)."""
    flat = [(li, t) for li, line in enumerate(lines) for t in tokens(line)]
    heard = [e4.norm(w["text"]) for w in asr_words if e4.norm(w["text"])]
    sm = difflib.SequenceMatcher(None, [t for _, t in flat], heard, autojunk=False)
    hit = sorted(flat[b.a + k][0] for b in sm.get_matching_blocks() if b.size >= 3 for k in range(b.size))
    if not hit:
        return lines
    lo, hi = hit[int(0.02 * (len(hit) - 1))], hit[int(round(0.98 * (len(hit) - 1)))]
    return lines[lo:hi + 1]


def run(cmd):
    t0 = time.time()
    r = subprocess.run(["/usr/bin/time", "-l", *map(str, cmd)], capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr[-2000:])
    rss = re.search(r"(\d+)\s+maximum resident set size", r.stderr)
    return time.time() - t0, int(rss[1]) if rss else None, r.stdout


def prepare(args):
    anns = {Path(p).parent.name[:2]: json.loads(Path(p).read_text())
            for p in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    for k, ann in sorted(anns.items()):
        case = args.work / k
        case.mkdir(parents=True, exist_ok=True)
        obs = json.loads(next(args.observations.glob(f"{k}*.json")).read_text())["words"]
        origin = ann["start"] - e4.PAD  # evidence clock zero on the master clock
        lead = sorted([w for w in obs if w["source"] == "lead"], key=lambda w: w["start"])
        lines = locate(lyric_lines(args.lyrics_root, ann["name"]), lead)
        (case / "expected.txt").write_text("\n".join(lines) + "\n")
        _, _, out = run([args.binary, "lyrics", "--lyrics", case / "expected.txt", "--espeak", args.espeak])
        plan = json.loads(out)
        (case / "plan.json").write_text(json.dumps(plan))
        (case / "pronunciations.json").write_text(json.dumps(
            {p["wordID"]: {"language": p["language"], "variants": p["variants"]} for p in plan["pronunciations"]}))
        words = [{"id": f'{w["range"]["start"]}:{w["range"]["length"]}', "text": w["text"]}
                 for line in plan["source"]["lines"] for w in line["words"]]
        (case / "words.json").write_text(json.dumps(words))
        # ASR hints: lead ASR words mapped to lyric words by sequence matching (text only).
        sm = difflib.SequenceMatcher(None, [e4.norm(w["text"]) for w in words],
                                     [e4.norm(w["text"]) for w in lead], autojunk=False)
        anchors = {}
        for tag, a0, a1, b0, b1 in sm.get_opcodes():
            if tag != "equal":
                continue
            for a, b in zip(range(a0, a1), range(b0, b1)):
                s, e = lead[b]["start"] - origin, lead[b]["end"] - origin
                if 0 <= s < e:
                    anchors[words[a]["id"]] = {"sample": round(s * RATE), "endSample": round(e * RATE), "weight": 0.6}
        (case / "ranged-anchors.json").write_text(json.dumps(anchors))
        (case / "asr-words.json").write_text(json.dumps(
            [{"text": w["text"], "span": {"start": round((w["start"] - origin) * RATE),
                                          "end": round((w["end"] - origin) * RATE)}} for w in lead]))
        (case / "context.json").write_text(json.dumps({"origin": origin, "name": ann["name"],
                                                       "lines": len(lines), "words": len(words),
                                                       "anchors": len(anchors)}))
        print(f"{k}: {len(lines)} lines, {len(words)} lyric words, {len(anchors)} ASR anchors", file=sys.stderr)


def load_case(case):
    ctx = json.loads((case / "context.json").read_text())
    text = {w["id"]: w["text"] for w in json.loads((case / "words.json").read_text())}
    asr = json.loads((case / "asr-words.json").read_text())
    return ctx, text, asr


def spans_to_words(pairs, origin, rate=RATE):
    return sorted([{"text": t, "start": origin + sp["start"] / rate, "end": origin + sp["end"] / rate,
                    "source": "lead"} for t, sp in pairs if sp and sp["end"] > sp["start"]],
                  key=lambda w: w["start"])


def extract(report, case, mode, shift=-0.077):
    """Systems derived from one native report."""
    ctx, text, asr = load_case(case)
    o, W = ctx["origin"], report["performance"]["words"]
    out = {}
    glob_ = [(text[w["id"]], next((c["span"] for c in w["candidates"] if c["path"] == "global"), None)) for w in W]
    if mode == "global":
        out["D native global (lyrics)"] = spans_to_words(glob_, o)
    if mode == "regional":
        out["D native regional proposed (lyrics)"] = spans_to_words(
            [(text[w["id"]], (w.get("proposed") or {}).get("span")) for w in W], o)
    if mode == "hybrid":
        # Tenth-pass style overlay: every lead ASR word kept; accepted phonetic spans replace mapped ones.
        accepted = {(w["originalASR"]["start"], w["originalASR"]["end"]): w["accepted"]["span"]
                    for w in W if w.get("accepted") and w.get("originalASR")}
        for label, sh in (("", 0.0), (" −77 ms on unaccepted", shift)):
            words = []
            for a in asr:
                key = (a["span"]["start"], a["span"]["end"])
                if key in accepted:
                    sp = accepted[key]; s, e = sp["start"] / RATE, sp["end"] / RATE
                else:
                    s, e = a["span"]["start"] / RATE + sh, a["span"]["end"] / RATE + sh
                words.append({"text": a["text"], "start": o + s, "end": o + e, "source": "lead"})
            out["D native hybrid overlay on lead ASR" + label] = sorted(words, key=lambda w: w["start"])
        out["D native hybrid occurrence events"] = spans_to_words(
            [(e.get("text", ""), e["span"]) for e in report["performance"]["events"] if e.get("text")], o)
    return out


def baseline(args):
    systems, cost = {}, {}
    for case in sorted(p for p in args.work.iterdir() if p.is_dir()):
        k = case.name
        evidence = args.evidence / f"{k}-lead.json"
        for mode in ("global", "regional", "hybrid"):
            dest = case / f"native-{mode}.json"
            cmd = [args.binary, "align", "--lyrics", case / "expected.txt", "--overrides", case / "pronunciations.json",
                   "--evidence", evidence, "--anchors", case / "ranged-anchors.json", "--output", dest]
            if mode != "global":
                cmd += ["--mode", mode, "--transcript", case / "asr-words.json"]
            else:
                cmd += ["--mode", "performance"]
            if mode == "hybrid":
                cmd += ["--waveform", e4_cut(args, k)]
            sec, rss, _ = run(cmd)
            cost.setdefault(mode, []).append((sec, rss))
            for name, words in extract(json.loads(dest.read_text()), case, mode).items():
                systems.setdefault(name, {})[k] = words
    for name, data in systems.items():
        (args.out / (re.sub(r"\W+", "_", name) + ".json")).write_text(json.dumps(data))
    print({m: (round(sum(s for s, _ in v), 1), max(r or 0 for _, r in v)) for m, v in cost.items()}, file=sys.stderr)


def e4_cut(args, k):
    return next(args.cuts.glob(f"{k}*")) / "lead.wav"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stage", choices=("prepare", "baseline"))
    p.add_argument("--corpus", type=Path)
    p.add_argument("--observations", type=Path)
    p.add_argument("--evidence", type=Path)
    p.add_argument("--work", type=Path, required=True)
    p.add_argument("--out", type=Path)
    p.add_argument("--field", default="accepted")
    p.add_argument("--dump-keys", action="store_true")
    p.add_argument("--binary", type=Path, default=BIN)
    p.add_argument("--espeak", default="espeak-ng")
    p.add_argument("--lyrics-root", type=Path, default=os.environ.get("PROTOKE_LYRICS_ROOT"))
    root = os.environ.get("PROTOKE_RESEARCH_ROOT")
    p.add_argument("--cuts", type=Path, default=Path(root) / "derived/e4" if root else None)
    args = p.parse_args()
    if args.stage == "prepare" and not args.lyrics_root:
        p.error("prepare requires --lyrics-root or PROTOKE_LYRICS_ROOT")
    if args.stage == "baseline" and not args.cuts:
        p.error("baseline requires --cuts or PROTOKE_RESEARCH_ROOT")
    args.work.mkdir(parents=True, exist_ok=True)
    prepare(args) if args.stage == "prepare" else baseline(args)


if __name__ == "__main__":
    main()
