import unittest
import numpy as np
from joint import resolve, utility, V, load
from contract import associate, interpolate
from freeze import check
from initials import softmask


class Research(unittest.TestCase):
    def test_overlap(self):
        w = [dict(start=0.1, end=0.5), dict(start=0.5, end=0.9)]
        p = resolve(w, [(0, 1, 0.54), (1, 0, 0.49)])
        self.assertEqual(round((p[0]["end"] - p[1]["start"]) * 48000), 2400)
        self.assertEqual(w[0]["end"], 0.5)
        self.assertEqual(resolve(w, [(1, 0, 0.89)]), w)

    def test_locked(self):
        for opt in (
            dict(manual=True),
            dict(timing_reliable=False),
            dict(status="manuallyVerified"),
            dict(status="manuallyLocked"),
            dict(status="deliberatelyUntimed"),
        ):
            w = [dict(start=0.1, end=0.5, **opt)]
            self.assertEqual(resolve(w, [(0, 1, 0.38)]), w)

    def test_utility(self):
        score, risk = utility(0.06, np.array([0.14, -0.07, -0.19]), np.array([0.5, 0.4, 0.1]))
        self.assertAlmostEqual(score, -0.8)
        self.assertAlmostEqual(risk["recover"], 0.5)
        self.assertAlmostEqual(risk["loss"], 0.4)
        self.assertAlmostEqual(risk["severe"], 0.1)

    def test_nullable(self):
        r = [dict(id="v", span=[1200, 4800]), dict(id="u", span=[4500, 5100])]
        p = associate(
            [
                [
                    dict(text="kn", state="absent"),
                    dict(text="ee", state="observed", ids=["v"]),
                    dict(text="e", state="silent"),
                ],
                [dict(text="á", state="partial", ids=["v"]), dict(text="sz", state="unknown")],
            ],
            r,
        )
        self.assertEqual([x["span"] for x in p["paths"][0]["groups"]], [None, [1200, 4800], None])
        self.assertEqual(p["paths"][1]["unlinked"], ["u"])
        self.assertEqual(interpolate(10, 110, [1, 3], trusted=True)[0]["span"], [10, 35])
        self.assertEqual(interpolate(10, 110, [1, 3], trusted=False), [])

    def test_deletion(self):
        m = softmask(32, 10, 20, 5)
        self.assertTrue(np.all(m[10:20] == 1))
        self.assertAlmostEqual(abs(np.diff(m)).max(), 0.2)

    def test_snapshot(self):
        check()
        for part, count, fix, lost in [("dev", 980, 360, [2, 1]), ("evaluation", 636, 203, [6, 1])]:
            stats = load(V / (part + ".json"))["methods"]["selected"]
            self.assertEqual(stats["scores"]["fix100"], fix)
            self.assertEqual(stats["scores"]["broken100"], lost)
            self.assertEqual(stats["paired"]["end"]["total"], count)
            for pairs in load(V / (part + "-pairs.json")).values():
                for p in pairs:
                    for m in p["landmarks"]:
                        self.assertAlmostEqual(sum(m["ownerMass"].values()), 1.0)
        self.assertEqual(load(V / "controls.json")["hard"]["metrics"]["hard"]["claim"], 0)


if __name__ == "__main__":
    unittest.main()
