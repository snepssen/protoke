import json
import unittest
import numpy as np
from features import CFG, OUT, measure, spectrum, geometry
from samples import fixtures
from alignment import paths, align, refine
from views import map_samples, stretch
from scoring import match


class E9Tests(unittest.TestCase):
    def test_splits(self):
        for key in ["fixtureTrain", "fixtureDev", "fixtureTest"]:
            for other in ["fixtureTrain", "fixtureDev", "fixtureTest"]:
                if key != other:
                    self.assertTrue(set(CFG[key]).isdisjoint(CFG[other]))
        for i, j in [("train", "dev"), ("dev", "test"), ("train", "test")]:
            for n in [0, -1]:
                self.assertTrue(
                    {a.split("/")[n] for a in CFG[i]}.isdisjoint({a.split("/")[n] for a in CFG[j]})
                )

    def test_hf_energy(self):
        sr = 48000
        x = np.sin(2 * np.pi * 15120 * np.arange(sr) / sr).astype("f")
        for ms in CFG["windowsMs"]:
            n, N = geometry(sr, ms)
            self.assertGreaterEqual(N, n)
            for pad in [1, 2]:
                f, p = spectrum(x, sr, ms, np.array([6000, 6120]), pad)
                self.assertLess(abs(f[p[0].argmax()] - 15120), sr / N)

    def test_edit_clock(self):
        for c in fixtures("test"):
            if c.group != "digital":
                continue
            g = int(c.name.split("-")[-2])
            for i in range(1, len(c.events)):
                self.assertEqual(c.events[i][0] - c.events[i - 1][1], round(g * c.sr / 1000))
            self.assertEqual(len(c.edges()[0]), 7)

    def test_views(self):
        x = np.zeros(22113, dtype="f")
        x[981] = 1
        for name in ["wsola", "paul", "short", "resample", "original"]:
            for f in CFG["factors"]:
                y, meta = stretch(x, 22050, f, name)
                centre, lo, hi = map_samples(meta, np.arange(len(y)), len(x), len(y))
                # A padding-only WSOLA span contributes no source samples.
                self.assertTrue(np.all(y[lo == hi] == 0))
                self.assertTrue(
                    np.all(((lo <= centre) & (centre < hi) & (hi <= len(x))) | (lo == hi))
                )
                peak = np.argmax(abs(y))
                self.assertTrue(lo[peak] <= 981 < hi[peak], name)

    def test_assignment(self):
        pred = np.array([0, 5])
        ref = np.array([4, 8])
        self.assertEqual(len(match(pred, ref, 4)[0]), 2)
        self.assertEqual(len(match(pred, ref[:1], 5)[0]), 1)
        self.assertEqual(len(match(pred, [], 5)[0]), 0)

    def test_manual(self):
        t = np.arange(1000) / 1000
        p = np.zeros((1000, 5))
        p[201, 0] = p[804, 1] = 1
        w = dict(start=0.2, end=0.8, text="stop")
        for state in ["manuallyVerified", "manuallyLocked", "deliberatelyUntimed"]:
            locked = dict(w, status=state)
            self.assertEqual(refine(locked, t, p, 0.5), locked)
        self.assertEqual(refine(w, t, p, 0.5)["start"], 0.201)
        self.assertEqual(refine(w, t, p, 0.5)["end"], 0.804)
        self.assertEqual(w["start"], 0.2)
        self.assertIsNone(align(dict(text="skip"), None, None, None, 48000, 0.5)["prior"])

    def test_no_invented_times(self):
        self.assertEqual(paths("watch")[0][1][-1][0], "tch")
        self.assertEqual(paths("sing")[0][1][-1][0], "ng")
        t, x, _ = measure(np.zeros(22050, dtype="f"), 22050)
        self.assertTrue(np.all(np.isfinite(x)))
        row = align(
            dict(text="watch", start=0.01, end=0.9), t, x, np.zeros((len(t), 5)), 22050, 0.5
        )
        self.assertEqual(row["edgeIntervals"], [])
        self.assertFalse(row["automatic"])
        self.assertEqual("".join(i["letters"] for i in row["hypotheses"][0]["links"]), "watch")
        self.assertEqual(len(row["observations"]), 1)

    def test_zoom_preserves_scores_and_audio(self):
        if not (OUT / "direct.pt").exists():
            self.skipTest("requires trained model and E3 assets")
        from microscope import tile, audio

        a, b = 1732800, 1763040
        narrow = json.loads(tile("07", a, b, 5.5, 44, "dry", "stft", 1024))
        wide = json.loads(tile("07", a - 5000, b + 5000, 11, 88, "dry", "stft", 650))
        self.assertEqual(narrow["lines"], [r for r in wide["lines"] if a <= r[0] <= b])
        self.assertEqual(narrow["events"], [r for r in wide["events"] if a <= r[0] < b])
        np.testing.assert_array_equal(
            audio("07", "lead", a, b, "noise"),
            audio("07", "lead", a - 5000, b + 5000, "noise")[5000:-5000],
        )

    def test_paired_grid(self):
        if not (OUT / "views.json").exists():
            self.skipTest("run comparison first")
        v = json.loads((OUT / "views.json").read_text())
        self.assertEqual(len(v), 43)
        for row in v.values():
            self.assertEqual(row["direct"]["digital"]["10"]["on"]["n"], 147)
            self.assertEqual(row["direct"]["digital"]["10"]["off"]["n"], 147)


if __name__ == "__main__":
    unittest.main()
