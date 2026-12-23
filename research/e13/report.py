"""Audit the immutable candidate at both the benchmark clock and integer sample clock."""

import numpy as np
from collections import defaultdict, Counter
from freeze import check
from joint import load, save, V, rows, apply
from experiment import audit


def read(n):
    return load(V / (n + ".json"))


def summarize(part):
    record = read(part)
    pairs = read(part + "-pairs")
    cfg = load("frozen.json")
    cuts = cfg["cuts"][cfg["variant"]]
    bySong = {}
    strat = defaultdict(Counter)
    samples = []
    confidence = [[], []]
    actions = []
    for k, events in pairs.items():
        raw = rows(k)
        pred = apply(k, events, "joint", cuts)
        saved = read(part + "-selected")[k]
        bySong[k] = audit([k], {k: pred}, "selected")[0]
        for j, r in enumerate(raw):
            side = r["side"]
            key = ["start", "end"][side]
            i = r["index"]
            t = pred[i][key]
            rate = r["rate"]
            assert round(t * rate) == saved[i][key + "Sample"]
            if t == r["prior"]:
                continue
            assert r["trust100"] < 0.90 and r["usable"]
            pair = events[i + side - 1]
            action = pair["actions"][1 - side]
            labels = [pair["lane"], *pair["flags"]]
            truth = r["reference"]
            hit = None if truth is None else abs(t - truth) <= 0.1
            prev = truth is not None and abs(r["prior"] - truth) <= 0.1
            lost = bool(prev and not hit)
            confidence[side].append(
                (float(action["risk"]["within100"]), hit, lost, action["score"])
            )
            actions.append(
                dict(
                    song=k,
                    index=i,
                    word=r["word"],
                    edge=key,
                    rate=rate,
                    fromSample=round(r["prior"] * rate),
                    toSample=round(t * rate),
                    score=action["score"],
                    confidence=action["risk"]["within100"],
                    basis="inferred",
                    accepted=False,
                )
            )
            if truth is None:
                continue
            for label in labels:
                strat[key + "/" + label].update(
                    moved=1, lost=int(lost), rescued=int(not prev and hit)
                )
            u, v = [abs(round(x * rate) - round(truth * rate)) for x in (r["prior"], t)]
            for ms in (100, 200, 500):
                if u <= rate * ms / 1000 < v:
                    samples.append(dict(song=k, index=i, side=key, threshold=ms))
    conf = {}
    for side, key in enumerate(["start", "end"]):
        q = sorted(confidence[side], key=lambda r: -r[0])
        out = []
        for n in sorted(set(max(1, round(len(q) * i / 20)) for i in range(1, 21))):
            a = q[:n]
            out.append(
                dict(
                    n=n,
                    coverage=n / record["methods"]["selected"]["paired"][key]["total"],
                    threshold=a[-1][0],
                    meanScore=np.mean([v[0] for v in a]),
                    empirical=sum(v[1] is True for v in a) / n,
                    lost=sum(v[2] for v in a),
                    risk=sum(v[2] for v in a) / n,
                )
            )
        conf[key] = out
    save(part + "-actions", dict(schema="protoke.research.proposals/1", moves=actions))
    return dict(
        **record,
        bySong=bySong,
        byContext=strat,
        sampleClockLosses=samples,
        confidenceCoverage=conf,
        utilitySweep=read(part + "-curves"),
    )


def chart(result):
    from PIL import Image, ImageDraw, ImageFont

    im = Image.new("RGB", (1400, 800), "#101e29")
    g = ImageDraw.Draw(im)

    def text(x, y, s, size=19, color="#dfeff6"):
        g.text(
            (x, y),
            s,
            font=ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", size),
            fill=color,
        )

    text(55, 30, "E13    /    What happens as we include less certain edits?", 34)
    text(
        55,
        86,
        "Edits ranked by predicted success within 100 ms. Coverage is the share of all native edges on that side.",
        22,
    )
    for col, name in enumerate(["start", "end"]):
        x0 = 105 + 660 * col
        text(x0, 142, "Word " + name, 25)
        for row in [0, 1]:
            y0 = 220 + row * 260
            top = 1 if row == 0 else 0.10
            text(
                x0,
                y0 - 37,
                "Mean confidence (solid) and observed success (dotted)"
                if not row
                else "Previously good edges lost / edits attempted",
                18,
            )
            for i in range(5):
                y = y0 + 40 * i
                g.line((x0, y, x0 + 570, y), fill="#304552")
                text(x0 - 65, y - 10, f"{top * (4 - i) * 25:g}%", 16)
            for i in range(8):
                text(x0 + i * 570 / 7 - 9, y0 + 169, str(i * 5) + "%", 15)
            for part, c in [("dev", "#72ebcb"), ("evaluation", "#ffae79")]:
                points = result[part]["confidenceCoverage"][name]
                for k in ["meanScore", "empirical"] if not row else ["risk"]:
                    xy = [
                        (x0 + p["coverage"] / 0.35 * 570, y0 + 160 - 160 * p[k] / top)
                        for p in points
                    ]
                    if k == "empirical":
                        for x, y in xy:
                            g.ellipse((x - 3, y - 3, x + 3, y + 3), fill=c)
                    else:
                        g.line(xy, fill=c, width=3)
    text(105, 723, "Development", 22, "#72ebcb")
    text(300, 723, "Retrospective evaluation", 22, "#ffae79")
    text(640, 723, "Fixed operating point. No threshold chosen from these curves.", 19)
    im.save(V / "coverage.png")


def main():
    check()
    result = {p: summarize(p) for p in ("dev", "evaluation")}
    result.update(
        schema="protoke.e13/1",
        independentLabels=0,
        productionChanges=False,
        configuration=load("frozen.json"),
        controls=read("controls"),
        initials={
            s: {k: v for k, v in read("initial-" + s).items() if k != "cases"}
            for s in ("dev", "test", "hold")
        },
        repeats=read("repeat")["metrics"],
    )
    damage = [x for s in ("dev", "evaluation") for x in read(s + "-damage")]
    save("damage", damage)
    save("severe", [r for r in damage if 200 in r["broken"] or 500 in r["broken"]])
    save("benchmark", result)
    chart(result)
    print("Every proposed sample matches. Checksums verified.")
    for part in ("dev", "evaluation"):
        print(part, Counter(x["side"] for x in result[part]["sampleClockLosses"]))
        print({k: v[-1] for k, v in result[part]["confidenceCoverage"].items()})


if __name__ == "__main__":
    main()
