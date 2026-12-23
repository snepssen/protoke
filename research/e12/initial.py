"""Exploratory one-sided anchor corruption and deletion, separate from E11's masked landmark."""

from collections import defaultdict, Counter
from evidence import dump, load
from groups12 import inputs, measure, direct, alternatives, refs, measure_links


def main():
    conf = load("group-fit")
    totals = defaultdict(Counter)
    details = []
    for split in ["test", "hold"]:
        for c in inputs(split):
            if c.group != "sing":
                continue
            for word, seq in refs(c):
                if len(seq) < 2:
                    continue
                a, b = seq[0][:2]
                end = seq[-1][1]
                for mode in ("lateStart", "deleted"):
                    y = c.x.copy()
                    if mode == "deleted":
                        y[round(a * c.sr) : round(b * c.sr)] = 0
                    t, x, _ = measure(y, c.sr)
                    w = dict(text=word.replace("|", ""), start=b, end=end)
                    alt, _ = alternatives(w, t, x, direct(x), c.sr, conf)
                    for key in ("E9", "E10", "E11", "trust", "selected", "bothDirections"):
                        links = alt[key]
                        err, _ = measure_links(links, word, seq, c.sr)
                        good = [v is not None and bool(max(abs(v)) <= 30) for v in err]
                        first = bool(
                            links and links[0]["letters"] == word.split("|")[0] and links[0]["span"]
                        )
                        out = totals[split + "/" + mode + "/" + key]
                        out["words"] += 1
                        out["initialClaim"] += first
                        if mode == "lateStart":
                            out["initialRecovered"] += good[0]
                        out["remainingCorrect"] += sum(good[1:])
                        out["remaining"] += len(good) - 1
                        out["lastCorrect"] += good[-1]
                        details.append(
                            dict(
                                split=split,
                                clip=c.name,
                                mode=mode,
                                method=key,
                                rate=c.sr,
                                initialSamples=[round(a * c.sr), round(b * c.sr)],
                                word=word,
                                initialClaim=first,
                                later=good[1:],
                            )
                        )
    dump("initial", totals)
    dump("initial-details", details)
    for k, v in totals.items():
        if k.startswith("hold/"):
            print(k, dict(v))


if __name__ == "__main__":
    main()
