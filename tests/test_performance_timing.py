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


def word(text, start, end, **more):
    return dict(text=text, start=start, end=end, **more)


def spans(lines):
    return [(w["text"], round(w["start"], 3), round(w["end"], 3)) for line in lines for w in line]


def shown(lines):
    return spans([performance_timing.display([w for line in lines for w in line])[0]])


class PerformanceTimingTests(unittest.TestCase):
    def test_slightly_overlapping_words_are_all_kept(self):
        words = [word("one", 1, 1.33), word("more", 1.3, 1.63), word("time", 1.6, 2)]
        published, _ = performance_timing.project({}, words, words, 3)
        self.assertEqual(spans(published), [("one", 1, 1.33), ("more", 1.3, 1.63), ("time", 1.6, 2)],
                         "neighbouring sounds may genuinely overlap")
        self.assertEqual(shown(published), [("one", 1, 1.3), ("more", 1.3, 1.6), ("time", 1.6, 2)])
        self.assertEqual(spans(published)[0][2], 1.33, "displaying does not change the published words")
        self.assertEqual(spans(performance_timing.project({}, words, words, 3, 2)[0]), shown(published))

    def test_an_unwritten_word_fits_beside_a_lyric(self):
        lyric = word("written", 1, 1.33)
        lines, _ = performance_timing.project({}, [lyric, word("extra", 1.3, 1.6)], [lyric], 3)
        self.assertEqual(spans(lines), [("written", 1, 1.33), ("extra", 1.3, 1.6)])
        self.assertEqual(shown(lines), [("written", 1, 1.3), ("extra", 1.3, 1.6)])

    def test_a_second_voice_does_not_shorten_a_held_note(self):
        words = [word("held", 1, 3), word("counter", 1.5, 1.8), word("line", 1.9, 2.2), word("after", 3.1, 3.4)]
        for written in (words, [words[0], words[3]]):
            with self.subTest(written=len(written)):
                lines, _ = performance_timing.project({}, words, written, 4)
                self.assertEqual(spans(lines), [(w["text"], w["start"], w["end"]) for w in words])
                self.assertEqual(shown(lines), [("held", 1, 1.5), ("counter", 1.5, 1.8), ("line", 1.9, 2.2),
                                                ("after", 3.1, 3.4)])

    def test_another_spelling_of_a_lyric_is_not_a_second_voice(self):
        lines, _ = performance_timing.project({}, [word("wait", 1, 1.4)], [word("wade", 1, 1.4)], 3)
        self.assertEqual(spans(lines), [("wade", 1, 1.4)])
        lines, _ = performance_timing.project({}, [word("wait", 1.2, 1.4)], [word("wade", 1, 1.4)], 3)
        self.assertEqual(spans(lines), [("wade", 1, 1.4)], "the lyric's own word was not recognised separately")

    def test_words_sung_at_once_are_both_shown_and_one_is_highlighted(self):
        words = [word("lead", 1, 1.5), word("backing", 1.01, 1.6), word("next", 2, 2.4)]
        lines, _ = performance_timing.project({}, words, words, 3)
        self.assertEqual(spans(lines), [(w["text"], w["start"], w["end"]) for w in words])
        visible, _ = performance_timing.display([w for line in lines for w in line])
        self.assertEqual([w.get("timing_reliable", True) for w in visible], [True, False, True])

    def test_editing_starts_from_what_is_shown(self):
        with tempfile.TemporaryDirectory() as folder:
            words = [word("held", 1, 3), word("counter", 1.5, 1.8), word("after", 3.1, 3.4)]
            draft = lyric_sync.Draft(Path(folder) / "edits.json", [words], 4)
            self.assertEqual([draft.focus(0)[k] for k in ("start", "end", "high")], [1, 1.5, 1.5])
            draft.save(1, [1.5, 1.9], revisit=True)
            self.assertEqual(lyric_sync.Draft(draft.path, [words], 4).edits, {"1": [1.5, 1.9]})
            visible, _ = performance_timing.display(draft.resolved()[0])
            self.assertEqual([(w["start"], w["end"]) for w in visible], [(1, 1.5), (1.5, 1.9), (3.1, 3.4)])

    def test_corrections_to_the_earlier_recognised_timeline_survive(self):
        with tempfile.TemporaryDirectory() as folder:
            words, path = [word("one", 1, 1.33), word("more", 1.3, 1.63)], Path(folder) / "edits.json"
            old, _ = performance_timing.project({}, words, words, 3, 2)
            lyric_sync.Draft(path, old, 3).save(1, [1.35, 1.6], revisit=True)
            self.assertEqual(performance_timing.observed(path, words, 3).edits, {"1": [1.35, 1.6]})

    def test_hand_timing_is_never_trimmed(self):
        fixed = word("mine", 1, 1.4, manual=True)
        for words in ([fixed, word("next", 1.35, 1.8)], [word("last", .7, 1.05), fixed]):
            lines, _ = performance_timing.project({}, [], words, 3)
            self.assertIn(("mine", 1, 1.4), spans(lines))
            self.assertIn(("mine", 1, 1.4), shown(lines))
            self.assertEqual(len(spans(lines)), 2)

    def test_phonemes_add_sounds_without_moving_words(self):
        evidence = report()
        evidence["enhancement"]["words"][0]["baseline"] = {"span": {"start": 300, "end": 800}}
        words = [word("paper", .3, .8), word("absent", .8, 1)]
        plain, _ = performance_timing.project({}, words, words, 3)
        lines, _ = performance_timing.project(evidence, words, words, 3)
        self.assertEqual(spans(lines)[:2], spans(plain))
        self.assertEqual([(p["symbol"], p["start"], p["end"]) for p in lines[0][0]["acousticPhones"]],
                         [("p", .4, .55), ("ɜ", .65, .8)])
        self.assertNotIn("acousticPhones", lines[0][1])

    def test_explicit_download_publishes_only_verified_pinned_assets(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            data = [b"test ONNX weights", b"test vocabulary"]
            hashes = {name: hashlib.sha256(value).hexdigest()
                      for name, value in zip(ipa_model.FILES, data)}
            # Without the store: with it, this would reach the models installed on this computer.
            with patch.object(ipa_model, "FILES", hashes), patch.object(ipa_model, "managed_root", return_value=root), \
                    patch.object(ipa_model.model_store, "available", return_value=False):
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

    def test_a_repeat_over_published_words_keeps_them(self):
        # Published words carry the ids of the sounds inside them, and no kind of their own.
        evidence = report()
        evidence["enhancement"]["words"][0]["baseline"] = {"span": {"start": 400, "end": 900}}
        evidence["performance"]["events"][0].update(
            unit="phrase", acousticSimilarity=0.98, repeatOf="earlier", span={"start": 350, "end": 1000})
        words = [word("Paper", .4, .9)]
        lines, _ = performance_timing.project(evidence, words, words, 2)
        self.assertEqual([("Paper", .4, .9), ("again", 1.48, 1.85)], spans(lines))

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
