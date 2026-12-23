import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from transcribe.mlx_parakeet import MlxParakeetEngine


class MLXChunkingTests(unittest.TestCase):
    def test_long_form_uses_chunk_progress_and_original_word_times(self):
        used = []
        token = SimpleNamespace(text="▁paper", start=73.12, end=73.58)

        class FakeModel:
            def transcribe(self, audio, *, chunk_duration, overlap_duration, chunk_callback):
                used.append((audio, chunk_duration, overlap_duration))
                chunk_callback(60, 120)
                return SimpleNamespace(sentences=[SimpleNamespace(tokens=[token])])

        fake_module = SimpleNamespace(from_pretrained=lambda _: FakeModel())
        progress = []
        with patch.object(MlxParakeetEngine, "availability", return_value=(True, "")), \
                patch("transcribe.mlx_parakeet.native.mlx_version", return_value=None), \
                patch.dict(sys.modules, {"parakeet_mlx": fake_module}), \
                patch("transcribe.mlx_parakeet.hub.pinned_snapshot", return_value=None):
            words = MlxParakeetEngine().transcribe("long.wav", lambda fraction, message: progress.append((fraction, message)))
        self.assertEqual([("long.wav", 60, 8)], used)
        self.assertEqual([{"text": "paper", "start": 73.12, "end": 73.58}], words)
        self.assertTrue(any(message == "Recognising the next section" for _, message in progress))


if __name__ == "__main__":
    unittest.main()
