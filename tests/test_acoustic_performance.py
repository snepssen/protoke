import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import acoustic_performance as ap  # noqa: E402


class AcousticPerformanceTests(unittest.TestCase):
    def test_unverified_files_are_not_discovered(self):
        with tempfile.TemporaryDirectory() as folder:
            for name in ap.FILES:
                Path(folder, name).write_text("not the model")
            with mock.patch.object(ap, "managed_root", return_value=Path(folder)), \
                    mock.patch.dict(os.environ, {"HF_HUB_CACHE": folder, "PROTOKE_MUSIC_MODEL_DIR": folder}):
                self.assertIsNone(ap.discover())

    def test_analysis_is_skipped_without_the_model(self):
        with mock.patch.object(ap, "discover", return_value=None):
            self.assertEqual(ap.analyse("song.wav", None, [], ""), (None, None))

    def test_runtime_requires_the_native_capability(self):
        for output, code, expected in (('{"found":true,"version":"1.24.2"}', 0, True), ('{"found":true}', 0, False),
                                       ("protokealign perform", 0, False), ('{"version":"1.24.2"}', 1, False)):
            with self.subTest(output=output, status=code), mock.patch.dict(ap.ipa_model._REPORTS, clear=True), \
                 mock.patch.dict(ap.os.environ, {"PROTOKE_PHONETIC_CLI": __file__}), \
                 mock.patch.object(ap.ipa_model.subprocess, "run", return_value=mock.Mock(stdout=output, returncode=code)) as run:
                self.assertEqual(ap.runtime(), expected)
                self.assertEqual(run.call_args.args[0], [__file__, "runtime"])

    def test_fused_words_keep_provenance(self):
        timeline = {"words": [{"text": "na", "start": 1.0, "end": 1.2, "timing": "music-arbitration", "language": "pl"},
                              {"text": "hey", "start": 2.0, "end": 2.3, "timing": "asr"}],
                    "events": [{"unlabelled": True}, {"unlabelled": False}], "passages": [{"decision": "replace"}],
                    "counts": {"retimed": 1, "gapInserts": 0}, "activity": {"activeSeconds": 12.4}}
        words = ap.fused_words(timeline)
        self.assertEqual(words[0], {"text": "na", "start": 1.0, "end": 1.2, "timing": "music-arbitration", "language": "pl"})
        self.assertNotIn("language", words[1])
        self.assertIn("1 passages re-recognised", ap.summary(timeline))
        self.assertIn("1 without words", ap.summary(timeline))


if __name__ == "__main__":
    unittest.main()
