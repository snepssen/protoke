import os
import hashlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import wave

import app
import face_visemes
import ipa_model
import lyric_sync
import lyrics_engine
import performance_timing
import track_assets


def report():
    def enhancement(key, start, end, syllables=()):
        return {"id": key, "onset": {"sample": start, "provenance": "phoneticRefinement"},
                "offset": {"sample": end, "provenance": "spectralRefinement"}, "syllables": syllables}

    def syllable(start, end, symbol):
        span = {"start": start, "end": end}
        return {"span": span, "phones": [{"span": span, "expected": {"symbol": symbol}}]}

    def event(key, start, end, kind, text):
        return {"id": key, "span": {"start": start, "end": end}, "kind": kind, "text": text,
                "sourceWordIDs": ["0:5"] if kind == "repeated" else []}

    return {
        "sampleRate": 1000, "lyrics": {"lines": [{"words": [
            {"text": "Paper", "range": {"start": 0, "length": 5}},
            {"text": "absent", "range": {"start": 6, "length": 6}},
        ]}]},
        "enhancement": {"words": [enhancement("0:5", 400, 900, [
            syllable(400, 550, "p"), syllable(650, 900, "ɜ")]), {"id": "6:6"}]},
        "performance": {"events": [
            event("repeat", 1050, 1400, "repeated", "Paper"),
            event("extra", 1480, 1850, "added", "again"),
            event("fragment", 1900, 2000, "unidentified", None),
        ]},
    }


class PerformanceTimingTests(unittest.TestCase):
    def test_explicit_download_publishes_only_verified_pinned_assets(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            data = [b"test ONNX weights", b"test vocabulary"]
            hashes = {name: hashlib.sha256(value).hexdigest()
                      for name, value in zip(ipa_model.FILES, data)}
            with patch.object(ipa_model, "FILES", hashes), patch.object(ipa_model, "managed_root", return_value=root):
                with patch.object(ipa_model, "urlopen", side_effect=[io.BytesIO(data[0]), io.BytesIO(b"corrupt")]):
                    with self.assertRaises(ValueError):
                        ipa_model.install()
                self.assertIsNone(ipa_model.discover())
                with patch.object(ipa_model, "urlopen", side_effect=[io.BytesIO(value) for value in data]):
                    self.assertTrue(ipa_model.install()["installed"])
                self.assertEqual(data, [path.read_bytes() for path in ipa_model.discover()])

    def test_performed_draft_contains_repeat_addition_and_supported_syllables(self):
        lines, summary = performance_timing.project(report(), [], [], 2)
        words = [w for line in lines for w in line]
        self.assertEqual(["Paper", "Paper", "again"], [w["text"] for w in words])
        self.assertEqual(["written:0:5", "repeat", "extra"], [w["occurrenceID"] for w in words])
        self.assertEqual([1, 1, 1, 1, 2], [summary[key] for key in
                         ("unresolved", "added", "repeated", "fragments", "syllables")])
        adaptive, _ = performance_timing.presentation(words, lines, "adaptive")
        self.assertEqual(["Pa", "per"], [cue["active"] for cue in adaptive[0]["karaokeUnits"]])
        self.assertEqual([(0.4, 0.55, "mm"), (0.65, 0.9, "eh")], face_visemes.viseme_timeline(words[:1]))

    def test_dense_line_selects_phrase_highlighting_without_changing_editable_words(self):
        words = [{"text": str(i), "start": i / 20, "end": (i + 1) / 20} for i in range(6)]
        chosen, lines = performance_timing.presentation(words, None, "adaptive")
        self.assertEqual([w["text"] for w in words], [w["text"] for w in chosen])
        self.assertTrue(all(w["presentation"] == "phrase" for w in chosen))
        layout, _, _, _, _ = lyrics_engine.display_layout(chosen, lines)
        ass = lyrics_engine.build_ass(layout, {"active": "#FFFFFF", "inactive": "#888888", "accent": "#FFD400"})
        self.assertIn("0:00:00.30", ass)

    def test_phrase_repeat_keeps_its_identity_when_its_own_anchors_overlap(self):
        evidence = report()
        evidence["performance"]["events"][0].update(
            unit="phrase", acousticSimilarity=0.98, repeatOf="earlier")
        evidence["performance"]["events"][0]["span"] = {"start": 350, "end": 1000}
        lines, summary = performance_timing.project(evidence, [], [], 2)
        words = [word for line in lines for word in line]
        self.assertEqual(["repeat", "extra"], [w["occurrenceID"] for w in words])
        self.assertEqual(1, summary["repeated"])

    def test_companions_offer_a_choice_for_multiple_exact_matches(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ("Song.wav", "Song.md", "Song.txt", "My Song.md", "Song_(Vocals).wav"):
                (root / name).touch()
            assets = track_assets.resolve_track_assets(root / "Song.wav")
            self.assertIsNone(assets["lyrics"])
            self.assertEqual(2, len(assets["alternatives"]["lyrics"]))
            self.assertEqual(str(root / "Song_(Vocals).wav"), assets["vocals"])

    @unittest.skipUnless(app.FFMPEG, "FFmpeg is required for an actual render preview.")
    def test_prepare_preview_and_export_with_optional_files_and_without_model(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            audio = root / "Song.wav"
            with wave.open(str(audio), "wb") as stream:
                stream.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                stream.writeframes(bytes(16000 * 6))
            lyric = root / "Song.md"
            lyric.write_text("Song\nPaper again missing\n", encoding="utf-8")
            raw = [{"text": "Paper", "start": 0.3, "end": 0.7},
                   {"text": "again", "start": 0.85, "end": 1.25},
                   {"text": "extra", "start": 1.4, "end": 1.8}]
            lyric_sync.write_json(root / "Song.words.json", raw)
            original = lyric.read_bytes()
            settings = {**app.DEFAULTS, "separateVocals": False}
            workspace = root / "workspace"
            workspace.mkdir()
            with patch.dict(os.environ, {"PROTOKE_PHONETIC_CLI": ""}):
                prepared = app.prepare_studio_track({"log": []}, {"audio": str(audio)}, settings, str(workspace))
            info = app.studio_track(prepared)
            self.assertTrue(info["canEditWords"])
            self.assertEqual(["Paper", "again", "extra"], [w["text"] for w in info["words"]])
            self.assertEqual(0, info["summary"]["remaining"])
            self.assertEqual(1, info["summary"]["performance"]["unresolved"])
            self.assertEqual(original, lyric.read_bytes())
            preview = app.studio_clip(prepared, *prepared["draft"].resolved(), 0.5)
            self.assertGreater(Path(preview).stat().st_size, 0)
            original_draft = prepared["performanceDraft"]
            original_draft.save(0, [0.35, 0.65], revisit=True)
            original_draft.save(1, None, revisit=True)
            workspace2 = root / "reopened"
            workspace2.mkdir()
            with patch.dict(os.environ, {"PROTOKE_PHONETIC_CLI": ""}):
                reopened = app.prepare_studio_track({"log": []}, {"audio": str(audio)}, settings, str(workspace2))
            after = app.studio_track(reopened)["words"]
            self.assertEqual((0.35, 0.65, True), (after[0]["start"], after[0]["end"], after[0]["manual"]))
            self.assertTrue(after[1]["manualUntimed"])
            # A legacy pending word is also exportable without an approval.
            legacy = lyric_sync.Draft(root / "Song.sync.json", [[dict(raw[0], timing_reliable=False)]], 3)
            self.assertEqual(0, legacy.pending())
            job = {"_prepared": {0: dict(prepared, draft=legacy)}, "review": {0: {"state": "ready"}}}
            self.assertEqual([(0, "protect")], app.studio_render_plan(job, {"protectOutputs": True}))


if __name__ == "__main__":
    unittest.main()
