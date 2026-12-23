import json
import os
import shutil
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import app  # noqa: E402
import lyric_sync  # noqa: E402
import performance_timing  # noqa: E402
import portable_project  # noqa: E402
import track_assets  # noqa: E402

WORDS = [{"text": "sing", "start": 1.0, "end": 1.4}, {"text": "with", "start": 1.5, "end": 1.8},
         {"text": "me", "start": 1.9, "end": 2.4}]
RETIMED = [dict(word, start=word["start"] + .05) for word in WORDS]
TRACK = {"title": "Song", "lines": ["Sing with me"]}


class SavedTimingTests(unittest.TestCase):
    """The acoustic pass re-times new songs, never saved projects or hand corrections."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.audio = str(Path(folder.name) / "Song.wav")
        Path(self.audio).write_bytes(b"audio")

    def save(self, words, track):
        text = ("\n".join(track_assets.clean_reference_lines(track["lines"])) if track else "sing with me")
        baseline = self.draft(words).resolved()[0] if track else words
        performance_timing.recognise(self.audio, None, words, text, baseline, 3.0, lambda s: None, lambda m: None)

    def draft(self, words):
        lines = track_assets.clean_reference_lines(TRACK["lines"])
        reference = [line["words"] for line in app.lyrics_align.corrected_json(words, lines)[0]["lines"]]
        return lyric_sync.Draft(os.path.splitext(self.audio)[0] + ".sync.json", reference, 3.0)

    def test_a_project_saved_without_the_pass_keeps_its_timing(self):
        for track in (TRACK, None):
            with self.subTest(written=bool(track)):
                self.save(WORDS, track)
                self.assertIn("saved word timing", app.saved_timing(self.audio, None, WORDS, track, 3.0, True))
                self.assertIsNone(app.saved_timing(self.audio, None, WORDS, track, 3.0, False))

    def test_a_project_saved_with_the_pass_runs_it_again(self):
        self.save(RETIMED, TRACK)
        self.assertIsNone(app.saved_timing(self.audio, None, WORDS, TRACK, 3.0, True))

    def test_hand_corrections_are_never_retimed(self):
        source = self.draft(WORDS).source
        Path(self.audio).with_suffix(".sync.json").write_text(json.dumps({"source": source, "edits": {"1": [1.55, 1.85]}}))
        self.assertTrue(self.draft(WORDS).edits)
        self.assertFalse(self.draft(RETIMED).edits, "corrections do not survive re-timed words")
        for project in (True, False):
            self.assertIn("corrections", app.saved_timing(self.audio, None, WORDS, TRACK, 3.0, project))


@unittest.skipUnless(app.FFMPEG and app.FFPROBE, "Needs FFmpeg to read the song.")
class RemovedModelTests(unittest.TestCase):
    """Without the music model, a song keeps the timing the model gave it."""

    FUSED = [{"text": "sing", "start": 1.2, "end": 1.4, "timing": "music"}, {"text": "with", "start": 1.6, "end": 1.8, "timing": "music"},
             {"text": "me", "start": 1.9, "end": 2.4, "timing": "music"}, {"text": "again", "start": 2.5, "end": 2.8, "timing": "music"}]

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.timeline = {"words": self.FUSED, "events": []}
        for patch in (mock.patch.object(app.platform_support, "cache_dir", return_value=str(self.root / "cache")),
                      mock.patch.object(app, "evidence_cache", return_value=str(self.root / "evidence")),
                      mock.patch.object(app, "vocal_stem_for", return_value=None),
                      mock.patch.object(app.ipa_model, "capability", return_value=("model-absent", None)),
                      mock.patch.object(app.acoustic_performance, "analyse", side_effect=self.analyse)):
            patch.start()
            self.addCleanup(patch.stop)
        self.audio = self.root / "one" / "Song.wav"
        self.audio.parent.mkdir()
        with wave.open(str(self.audio), "wb") as sound:
            sound.setparams((1, 2, 8000, 0, "NONE", ""))
            sound.writeframes(bytes(8000 * 2 * 3))
        self.audio.with_suffix(".words.json").write_text(json.dumps(WORDS))

    def analyse(self, *_, health, **__):
        if self.timeline is None:
            health("model-absent", "The model is not installed. The speech recogniser's own timing is used.")
            return None, None
        health("succeeded")
        return self.timeline, None

    def prepare(self, audio, project=None, **choice):
        work = self.root / "work"
        work.mkdir(exist_ok=True)
        result = app.prepare_item({"log": []}, app.studio_inputs({"tracks": [{"project" if project else "audio": str(project or audio), **choice}]})[0],
                                  {**app.DEFAULTS, "separateVocals": False}, workspace=str(work))
        self.music = next(row for row in result["stages"] if row["stage"] == "music")
        return [(w["text"], w["start"]) for line in result["performance"]["lines"] for w in line]

    def save(self, name="project", old=False):
        """The song as a packed project; `old` as it was before the refined words were kept."""
        path = self.audio.with_suffix(".performance.json")
        value = json.loads(path.read_text())
        if old:
            value.pop("refined", None)
            path.write_text(json.dumps(value))
        prepared = {"audio": str(self.audio), "performance": value, "rawTranscript": str(self.audio.with_suffix(".words.json")),
                    "lyrics": next(map(str, self.audio.parent.glob("*.txt")), None)}
        manifest = portable_project.create(self.root / name, prepared, {})
        return manifest, Path(manifest).parent / "Song.wav"

    def test_the_song_and_its_copies_keep_their_timing(self):
        before = self.prepare(self.audio)
        self.assertIn("again", [word for word, _ in before])
        self.timeline = None
        self.assertEqual(self.prepare(self.audio), before)
        self.assertIn("keeps the timing", self.music["detail"])
        self.assertNotIn("recogniser's own", self.music["detail"])
        self.assertEqual(self.prepare(self.audio), before, "also the time after")
        manifest, copy = self.save()
        saved = copy.with_suffix(".performance.json").read_bytes()
        self.assertEqual(self.prepare(copy, manifest), before)
        self.assertEqual(copy.with_suffix(".performance.json").read_bytes(), saved)

    def test_a_project_from_before_the_words_were_kept_stays_as_it_was(self):
        for name, lyrics in (("heard", None), ("written", "Sing with me\nAgain")):
            with self.subTest(lyrics=lyrics):
                if lyrics:
                    self.audio.with_suffix(".txt").write_text(lyrics)
                self.timeline = {"words": self.FUSED, "events": []}
                before = self.prepare(self.audio)
                self.timeline = None
                manifest, copy = self.save(name, old=True)
                saved = copy.with_suffix(".performance.json").read_bytes()
                self.assertEqual(self.prepare(copy, manifest), before)
                self.assertIn("keeps the timing", self.music["detail"])
                self.assertEqual(copy.with_suffix(".performance.json").read_bytes(), saved)

    def test_a_project_with_other_words_or_lyrics_is_timed_again(self):
        self.audio.with_suffix(".txt").write_text("Sing with me")
        self.prepare(self.audio)
        self.timeline = None
        for number, old in enumerate((False, True)):
            for change in ("words", "lyrics", "paste"):
                with self.subTest(old=old, change=change):
                    manifest, copy = self.save(f"{change}-{number}", old=old)
                    choice = {}
                    if change == "words":
                        copy.with_suffix(".words.json").write_text(json.dumps(RETIMED[:2]))
                    elif change == "lyrics":
                        copy.with_suffix(".txt").write_text("Sing with me\nDancing")
                    else:
                        choice["lyricsText"] = "Sing with me\nDancing"
                    self.prepare(copy, manifest, **choice)
                    self.assertNotIn("keeps the timing", self.music["detail"])

    def test_other_recognised_words_are_not_replaced(self):
        self.prepare(self.audio)
        self.timeline = None
        self.audio.with_suffix(".words.json").write_text(json.dumps(RETIMED[:2]))
        self.assertEqual([word for word, _ in self.prepare(self.audio)], ["sing", "with"])


if __name__ == "__main__":
    unittest.main()
