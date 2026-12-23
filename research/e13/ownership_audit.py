"""Evaluate saved landmark votes and original source labels without selecting new thresholds."""

from collections import Counter, defaultdict
from joint import load, V, rows, track, save
from freeze import check


def report(stage):
    bank = load(V / (stage + "-pairs.json"))
    by = defaultdict(Counter)
    examples = []
    for song, events in bank.items():
        raw = rows(song)
        ann = track(song)
        lane = defaultdict(set)
        for e in ann["events"]:
            lane[e["songStart"], e["songEnd"]].add(e["source"])

        def source(i):
            return lane[raw[2 * i]["reference"], raw[2 * i + 1]["reference"]]

        for rec in events:
            i = rec["index"]
            l, r = raw[2 * i + 1 : 2 * i + 3]
            if None in [l["reference"], r["reference"]]:
                continue
            u, v = source(i), source(i + 1)
            label = (
                "lead to lead"
                if u == v == {"lead"}
                else "backing to backing"
                if u == v == {"backing"}
                else "different lanes"
                if (u == {"lead"} and v == {"backing"}) or (u == {"backing"} and v == {"lead"})
                else "shared or ambiguous"
            )
            gap = r["reference"] - l["reference"]
            kind = (
                "overlap"
                if gap < -0.01
                else "touch"
                if gap <= 0.035
                else "brief"
                if gap <= 0.15
                else "separated"
            )
            rel = rec["relation"]
            for cat in ["all", label, kind, rec["lane"], *rec["flags"]]:
                q = by[cat]
                q["n"] += 1
                q["relationCorrect"] += max(rel, key=rel.get) == kind
                q["overlaps"] += gap < -0.01
                for event in {h["sample"]: h for h in rec["landmarks"]}.values():
                    t = event["sample"] / rec["rate"]
                    a, b = [abs(t - z["reference"]) <= 0.03 for z in (l, r)]
                    name = (
                        "shared"
                        if a and b
                        else "leftOnly"
                        if a
                        else "rightOnly"
                        if b
                        else "unassigned"
                    )
                    d = event["ownerMass"]
                    prediction = max(d, key=d.get)
                    q["events"] += 1
                    q["correct"] += prediction == name
                    q["true_" + name] += 1
                    q["called_" + prediction] += 1
                    q["hit_" + name] += prediction == name
                    if cat == "all" and name != "unassigned":
                        examples.append(
                            dict(
                                song=song,
                                index=i,
                                words=[l["word"], r["word"]],
                                sample=event["sample"],
                                truth=name,
                                vote=prediction,
                                source=label,
                            )
                        )
    return dict(counts=by, examples=examples)


if __name__ == "__main__":
    check()
    save("ownership-audit", {k: report(k) for k in ("dev", "evaluation")})
