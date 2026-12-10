from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
import unittest

import render_usage


class RenderUsageTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "usage.sqlite3"
        self.store = render_usage.Store(self.path)

    def test_completed_looks_and_selected_motion_are_counted_separately(self):
        settings = {"visualMode": "party", "partyEffect": "shuffle", "accent": "#ffeeff",
                    "motionControls": {"frame": True, "frameSpeed": 0.5},
                    "audio": "/music/secret.wav", "outputDir": "/private"}
        self.store.record(settings, ["crest", "bounce", "crest"])
        self.store.record(settings, ["crest"])
        self.store.record({**settings, "partyEffect": "crest"}, ["crest"])
        self.store.record({**settings, "motionControls": {"frame": False, "lights": True}}, [])
        snapshot = render_usage.Store(self.path).snapshot()
        self.assertEqual(snapshot["total"], 4)
        self.assertEqual(snapshot["choices"], [{"key": "shuffle", "count": 2}, {"key": "crest", "count": 1}])
        self.assertEqual(snapshot["effects"], [{"key": "crest", "count": 3}, {"key": "bounce", "count": 1}])
        popular = snapshot["popular"][0]
        self.assertEqual(popular["count"], 2)
        self.assertNotIn("audio", popular["settings"])
        self.assertNotIn("outputDir", popular["settings"])
        self.store.save_preset("Night set", popular["id"])
        preset = render_usage.Store(self.path).snapshot()["presets"][0]
        self.assertEqual(preset["settings"], popular["settings"])
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.store.save_preset("night set", popular["id"])

    def test_simultaneous_exports_keep_all_counts(self):
        settings = {"visualMode": "still"}
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(lambda _: self.store.record(settings, []), range(12)))
        snapshot = self.store.snapshot()
        self.assertEqual(snapshot["total"], 12)
        self.assertEqual(snapshot["popular"][0]["count"], 12)
        self.assertEqual(len(snapshot["recent"]), 8)
