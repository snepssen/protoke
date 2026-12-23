import unittest
import numpy as np
from articulation import states, D, SR
from dynamics import animate


class VisorTest(unittest.TestCase):
    def setUp(self):
        self.d = dict(np.load(D / "lab.npz"))
        self.t = self.d["t"] / SR
        self.labels, self.poses, _ = states("lab", self.d)

    def test_controlled(self):
        for t, tag in [
            (1, "hum"),
            (2.6, "pause"),
            (3.1, "whistle"),
            (5, "frication"),
            (7, "vowel"),
            (8.54, "retrigger"),
        ]:
            self.assertEqual(self.labels[np.searchsorted(self.t, t)], tag)
        self.assertLess(self.poses[np.searchsorted(self.t, 3.2), 0], 0.4)
        self.assertLess(np.ptp(self.poses[(self.t > 6.6) & (self.t < 7.6), 1]), 0.001)

    def test_independent(self):
        start = np.arange(420) / 30
        ix = np.searchsorted(self.t, start)

        def run(**kw):
            return np.array(
                animate(
                    "lab",
                    self.d,
                    self.labels,
                    ix,
                    start,
                    dict(dict(motion=1.0, light=1.0, ceiling=0.91, reduced=False), **kw),
                )
            )

        self.assertTrue(np.array_equal(run()[:, 0], run(motion=0)[:, 0]))
        self.assertTrue(np.array_equal(run()[:, 1:], run(light=0)[:, 1:]))
        self.assertLessEqual(abs(np.diff(run()[:, 0])).max(), 0.060001)
        self.assertTrue(np.all(run(reduced=True)[:, 1:] == 0))
        self.assertAlmostEqual(np.ptp(run(reduced=True)[:, 0]), 0.0)

    def test_word_cue(self):
        self.d["words"] = [
            dict(
                text="a", start=6.7, end=7.6, acousticPhones=[dict(symbol="m", start=6.8, end=7.4)]
            )
        ]
        self.assertAlmostEqual(states("lab", self.d)[1][np.searchsorted(self.t, 7), 1], 0.0)
