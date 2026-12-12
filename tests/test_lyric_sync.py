from pathlib import Path
import tempfile
import unittest

import lyric_sync


class ManualSyncTests(unittest.TestCase):
    def setUp(self):
        self.lines = [[
            {"text": "before", "start": 0.5, "end": 1.0},
            {"text": "first", "start": 1.0, "end": 2.0, "timing_reliable": False},
            {"text": "second", "start": 2.0, "end": 3.0, "timing_reliable": False},
            {"text": "after", "start": 3.0, "end": 3.5},
        ]]
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "track.sync.json"

    def test_persist_manual_edit_and_hold_automatic_anchors(self):
        draft = lyric_sync.Draft(self.path, self.lines, 4)
        self.assertEqual(draft.bounds(1), (1, 3))
        for times in ((0.95, 1.5), (1.1, 3.01), (1.1, 1.11)):
            with self.assertRaises(ValueError):
                draft.save(1, times)
        draft.save(1, (1.2, 1.8))
        reopened = lyric_sync.Draft(self.path, self.lines, 4)
        self.assertEqual(reopened.pending(), 2)
        self.assertEqual(reopened.bounds(2), (1.8, 3))
        reopened.save(2, None)
        self.assertIsNone(reopened.pending())
        words, _ = reopened.resolved()
        self.assertEqual((words[1]["start"], words[1]["end"]), (1.2, 1.8))
        self.assertTrue(words[1]["timing_reliable"])
        self.assertFalse(words[2]["timing_reliable"])
        self.assertTrue(words[2]["manualUntimed"])
        self.assertNotIn("manualUntimed", words[1])
        self.assertEqual((words[2]["start"], words[2]["end"]), (1.8, 3.0))
        self.assertEqual(words[0], self.lines[0][0])
        self.assertEqual(words[-1], self.lines[0][-1])

    def test_preview_edit_does_not_save_and_stale_editor_cannot_replace(self):
        draft = lyric_sync.Draft(self.path, self.lines, 4)
        other = lyric_sync.Draft(self.path, self.lines, 4)
        words, _ = draft.resolved(tentative=(1, 1.5, 2.0))
        self.assertEqual(words[1]["start"], 1.5)
        self.assertFalse(self.path.exists())
        self.assertEqual(draft.pending(), 1)
        other.save(1, (1.1, 1.5))
        with self.assertRaisesRegex(ValueError, "another editor"):
            draft.save(1, (1.5, 2.0))
        self.assertEqual(draft.pending(), 2)

    def test_old_edits_are_ignored_when_the_reference_changes(self):
        lyric_sync.Draft(self.path, self.lines, 4).save(1, (1.1, 1.5))
        self.lines[0][1]["text"] = "changed"
        self.assertEqual(lyric_sync.Draft(self.path, self.lines, 4).pending(), 1)

    def test_revisit_keeps_later_edits_and_recomputes_bounds(self):
        draft = lyric_sync.Draft(self.path, self.lines, 4)
        draft.save(1, (1.1, 1.5))
        draft.save(2, (2.1, 2.6))
        self.assertEqual(draft.focus(1)["rightAnchor"], 2)
        with self.assertRaises(ValueError):
            draft.save(1, (1.5, 2.2), revisit=True)
        words, _ = draft.resolved(tentative=(1, 1.0, 1.4), revisit=True)
        self.assertEqual(words[1]["start"], 1.0)
        draft.save(1, (1.0, 1.4), revisit=True)
        reopened = lyric_sync.Draft(self.path, self.lines, 4)
        self.assertEqual(reopened.edits, {"1": [1.0, 1.4], "2": [2.1, 2.6]})
        self.assertIsNone(reopened.pending())

    def test_correcting_an_automatic_match_frees_earlier_start(self):
        draft = lyric_sync.Draft(self.path, self.lines, 4)
        self.assertEqual(draft.focus()["leftAnchor"], 0)
        draft.save(0, (0.25, 0.6), revisit=True)
        self.assertEqual(draft.focus()["low"], 0.6)
        draft.save(1, (0.65, 1.3))
        draft.save(2, None)
        draft.save(0, None, revisit=True)
        reopened = lyric_sync.Draft(self.path, self.lines, 4)
        self.assertIsNone(reopened.focus(1)["leftAnchor"])
        self.assertEqual(reopened.focus(1)["start"], 0.65)
        self.assertFalse(reopened.resolved()[0][0]["timing_reliable"])
