"""Exploratory safeguards, retrigger specificity, gap and spelling probes."""

import json
from collections import defaultdict
import numpy as np
from features import OUT, ROOT, CFG, dump, measure, peaks
from alignment import protect, align
from samples import clips, read
from model import Predictor
from scoring import evaluate, match, detect
import e7_repeats as e7
from songs import repeated

# Oracle group inventory. Orthography is supplied by the researcher. Only timing is scored.
LEX = {
    "m iy": "m|e",
    "t uw": "t|o",
    "dh ah": "th|e",
    "sh iy": "sh|e",
    "m ay": "m|y",
    "s ow": "s|o",
    "r ey n": "r|ai|n",
    "l aw ng": "l|o|ng",
    "n ey m": "n|a|me",
    "p uw l iy ng": "p|u|l|i|ng",
    "f ao r": "f|o|r",
    "w ey": "w|ay",
    "n ow": "n|o",
}


def probe(c, t, x, p, h):
    result = []
    seq = []
    for line in (OUT / "input" / (c.name.split(":")[0] + ".txt")).read_text().splitlines():
        a, b, phone = line.split()[:3]
        if phone not in ("sp", "sil"):
            seq.append((float(a), float(b), phone))
            continue
        if not seq:
            continue
        word = LEX.get(" ".join(s[2] for s in seq))
        start = seq[0][0] - int(c.name.split(":")[1])
        end = seq[-1][1] - int(c.name.split(":")[1])
        if word and start >= 0 and end <= len(c.x) / c.sr:
            row = align(dict(text=word.replace("|", ""), start=start, end=end), t, x, p, c.sr, h)
            spans = row.get("observations", [])
            links = row["hypotheses"][0]["links"] if row.get("hypotheses") else []
            good = 0
            count = 0
            cursor = 0
            for link in links:
                if link["indices"] and link["letters"]:
                    count += 1
                    for i, g in enumerate(word.split("|")):
                        if cursor == len("".join(word.split("|")[:i])) and g == link["letters"]:
                            left = spans[link["indices"][0]]["span"][0]
                            right = spans[link["indices"][-1]]["span"][1]
                            offset = int(c.name.split(":")[1])
                            good += int(
                                max(
                                    abs(left / c.sr + offset - seq[i][0]),
                                    abs(right / c.sr + offset - seq[i][1]),
                                )
                                <= 0.03
                            )
                cursor += len(link["letters"])
            result.append(
                dict(
                    clip=c.name,
                    start=start,
                    inventory=word,
                    correct=good,
                    proposed=count,
                    target=len(seq),
                    proposal=row,
                )
            )
        seq = []
    return result


def main():
    q = Predictor(OUT / "direct.pt")
    h = json.loads((OUT / "training.json").read_text())["thresholds"][0]
    gaps = defaultdict(lambda: dict(n=0, both=0, pause=0, exactZeroRun=0))
    guard = []
    groups = []
    repeat = []
    sustained = {}
    legacy = {}
    for c in clips("test"):
        t, x, s = measure(c.x, c.sr)
        p = q(x)
        guard.append((c, t, protect(t, x, p, s, h, c.sr)))
        if c.group == "sing":
            groups.extend(probe(c, t, x, p, q.h))
        if c.group == "sustain":
            sustained[c.name] = [len(a) for a in detect(c, t, p[:, :2], q.h)]
        if c.group != "digital":
            continue
        proposed = detect(c, t, p[:, :2], q.h)
        attacks = t[peaks(p[:, 3:4], 0.5, t[1] / c.sr)[0]]
        true = np.array([a for a, b, k in c.events if k == "repeat"])
        repeat.append([len(true), len(attacks), len(match(attacks, true, 0.01 * c.sr)[0])])
        for (_, a, _), (b, _, _) in zip(c.events, c.events[1:]):
            gap = round(1000 * (b - a) / c.sr)
            r = gaps[gap]
            r["n"] += 1
            r["both"] += int(
                min(abs(proposed[0] - b), default=1e6) <= 0.01 * c.sr
                and min(abs(proposed[1] - a), default=1e6) <= 0.01 * c.sr
            )
            r["pause"] += int(p[np.argmin(abs(t - (a + b) / 2)), 2] > 0.5)
            r["exactZeroRun"] += int(b > a and not c.x[a:b].any())
    for file in sorted((ROOT / "derived/e6-fixtures/fixtures").glob("*/fixture.json")):
        fx = json.loads(file.read_text())
        takes = {e["source"]["take"] for e in fx["events"] if "source" in e}
        if takes.intersection(CFG["fixtureTrain"] + CFG["fixtureDev"]):
            continue
        sig, sr = read(file.parent / "lead.wav")
        t, x, s = measure(sig, sr)
        p = q(x)
        runs = repeated(t, p, sr, q.h)
        r = e7.score(runs, *e7.fixture_reference(fx))
        r["insideVowel"] = [
            sum(
                (t[i] > e["start"] + 0.05 * sr) & (t[i] < e["end"] - 0.05 * sr)
                for i in peaks(p[:, :1], q.h, t[1] / sr)[0]
            )
            for e in fx["events"]
            if e["text"].startswith("ah")
        ]
        legacy[fx["name"]] = r
    dump(
        "audit.json",
        dict(
            guard=evaluate(guard, q.h),
            gap=gaps,
            repeatedAttack_N_pred_hit=np.sum(repeat, 0),
            controls=sustained,
            legacy=legacy,
            oracleGroups=groups,
        ),
    )


if __name__ == "__main__":
    main()
