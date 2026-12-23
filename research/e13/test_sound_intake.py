import copy
import unittest

import numpy as np

from sound_intake import check_export, confirm, pairs, project


class TestIntake(unittest.TestCase):
    def setUp(self):
        self.clocks = {"T01": (44100, 105840)}
        self.event = dict(id=1, start=0, end=4410, lane="lead", source="lead", label="ʃ/s",
                          capture=dict(mode="tap", speed=.25, start=4000, end=None), uncertain=False)
        self.trial = dict(id="T01", rate=44100, frames=105840, position=0, events=[self.event],
                          draft=None, note="", reviewed=False)
        self.data = dict(schema="protoke.sounds/1", units="clip samples", current="T01",
                         lane="lead", trials=[self.trial])

    def test_bad_clocks_bounds_and_ids(self):
        check_export(self.data, self.clocks)
        for kwargs in (dict(rate=48000), dict(events=[self.event]*2),
                       dict(events=[dict(self.event, end=105841)]),
                       dict(events=[dict(self.event, start=4410)]),
                       dict(events=[dict(self.event, capture=dict(self.event["capture"], start=-1))])):
            with self.assertRaises(ValueError):
                check_export(dict(self.data, trials=[dict(self.trial, **kwargs)]), self.clocks)

    def test_confirmation_is_bound_to_export_and_pending_trial(self):
        review = dict(confirmed=["T01"], sha256="test")
        with self.assertRaises(ValueError):
            confirm(self.data, review, "another")
        self.trial["draft"] = dict(self.event, label="different")
        with self.assertRaises(ValueError):
            confirm(self.data, review, "test")
        self.trial["draft"] = copy.deepcopy(self.event)
        confirm(self.data, review, "test")
        self.assertTrue(self.trial["reviewed"])
        self.assertEqual(len(self.trial["events"]), 1)
        with self.assertRaises(ValueError):
            confirm(self.data, review, "test")

    def test_offset_preserves_null_ends_and_speed(self):
        self.assertEqual(project(self.event, 12345)["masterEnd"], 16755)
        point = project(dict(self.event, end=None), 12345)
        self.assertIsNone(point["masterEnd"])
        self.assertEqual(point["capture"]["speed"], .25)
        self.assertEqual(point["masterStart"], 12345)

    def test_spectral_pair_and_exclusions(self):
        right = dict(self.event, id=2, start=4410, end=8820)
        self.trial["events"].append(right)
        t = np.arange(4410) / 44100
        y = np.r_[np.sin(2*np.pi*400*t), np.sin(2*np.pi*1800*t)]
        link, = pairs(self.trial, y)
        self.assertTrue(link["sameText"])
        self.assertGreater(link["delta"], .9)
        for kwargs in (dict(start=4852), dict(end=None), dict(uncertain=True),
                       dict(source="echo"), dict(lane="backing"), dict(end=7000)):
            self.trial["events"][1] = dict(right, **kwargs)
            self.assertEqual(list(pairs(self.trial, y)), [])


if __name__ == "__main__":
    unittest.main()
