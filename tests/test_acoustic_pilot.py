import copy
import json
from pathlib import Path
import tempfile
import unittest

import acoustic_pilot
import performance_timing


class AcousticPilotTests(unittest.TestCase):
    def setUp(self):
        self.word = dict(text="face", start=2.0, end=2.5, timing_reliable=True)
        self.snapshot = {
            "schema": acoustic_pilot.SNAPSHOT,
            "policy": acoustic_pilot.POLICY,
            "audioSHA256": "a" * 64,
            "masterRate": 48000,
            "masterSamples": 336000,
            "words": [{
                "text": "face", "startSample": 96000, "endSample": 120000,
                "presentation": {"sound": [
                    {"text": "f", "startSample": 96000, "endSample": 100800, "startKind": "published-word"},
                    {"text": "a", "startSample": 100800, "endSample": 112800, "startKind": "observed-internal"},
                    {"text": "ce", "startSample": 112800, "endSample": 120000, "startKind": "observed-internal"},
                ]},
            }],
        }

    def project(self, word, mode="adaptive", snapshot=None):
        words = [word]
        return acoustic_pilot.project(words, [words], snapshot or self.snapshot, mode)

    def test_strict_scope_preserves_clock_and_shared_line_identity(self):
        words, lines = self.project(self.word)
        self.assertIs(words[0], lines[0][0])
        self.assertEqual((words[0]["start"], words[0]["end"]), (2.0, 2.5))
        self.assertEqual([p["active"] for p in words[0]["karaokeUnits"]], ["f", "a", "ce"])
        self.assertNotIn("karaokeUnits", self.word)
        word_mode, _ = acoustic_pilot.project(words, lines, self.snapshot, "word")
        self.assertEqual(word_mode[0]["karaokeUnits"], [])

    def test_locked_untimed_edited_and_ambiguous_words_keep_original_metadata(self):
        for changed in (
            dict(self.word, manual=True),
            dict(self.word, manualUntimed=True),
            dict(self.word, timing_reliable=False),
            dict(self.word, start=2.00005),
            dict(self.word, text="Face"),
        ):
            self.assertIs(self.project(changed)[0][0], changed)
        duplicates = [self.word, dict(self.word)]
        self.assertIs(acoustic_pilot.project(duplicates, None, self.snapshot, "sound")[0], duplicates)

    def test_nonobserved_cuts_and_wrong_source_fall_back(self):
        invalid = copy.deepcopy(self.snapshot)
        invalid["words"][0]["presentation"]["sound"][1]["startKind"] = "interpolated"
        self.assertIs(self.project(self.word, snapshot=invalid)[0][0], self.word)
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "projection.json"
            p.write_text(json.dumps(self.snapshot), encoding="utf-8")
            self.assertIsNone(acoustic_pilot.read_projection(p, "b" * 64, 48000, 336000))
            self.assertIsNone(acoustic_pilot.read_projection(p, "a" * 64, 44100, 336000))
            self.assertIsNone(acoustic_pilot.read_projection(p, "a" * 64, 48000, 335999))
            self.assertEqual(acoustic_pilot.read_projection(p, "a" * 64, 48000, 336000), self.snapshot)

    def test_word_edges_between_samples_keep_their_sounds(self):
        for shift in (-.4, .4):
            word = dict(self.word, start=(96000 + shift) / 48000, end=(120000 + shift) / 48000)
            units = self.project(word, "sound")[0][0]["karaokeUnits"]
            self.assertEqual([p["active"] for p in units], ["f", "a", "ce"])

    def shown(self, *others, word=None):
        """The pilot's cuts for the words as displayed, with the published words left alone."""
        words = sorted([word or self.word, *others], key=lambda w: w["start"])
        before = copy.deepcopy((words, self.snapshot))
        display, _ = performance_timing.display(words)
        projection = acoustic_pilot.shown(self.snapshot, words, display)
        self.assertEqual((words, self.snapshot), before, "the evidence is never edited")
        return acoustic_pilot.project(display, None, projection, "sound")[0]

    def test_coarticulation_shortens_only_the_last_shown_sound(self):
        face = self.shown(dict(text="it", start=2.45, end=2.7))[0]
        self.assertEqual([p["active"] for p in face["karaokeUnits"]], ["f", "a", "ce"])
        self.assertAlmostEqual(face["karaokeUnits"][-1]["end"], 2.45)
        self.assertAlmostEqual(face["karaokeUnits"][-1]["start"], 2.35)
        self.assertEqual((self.word["start"], self.word["end"]), (2.0, 2.5))

    def test_a_word_that_loses_a_whole_sound_is_shown_whole(self):
        face = self.shown(dict(text="it", start=2.3, end=2.7))[0]
        self.assertFalse(face.get("karaokeUnits"))
        self.assertEqual((face["start"], face["end"]), (2.0, 2.3))

    def test_sound_timing_joins_a_last_part_that_became_too_short(self):
        self.snapshot["schema"] = acoustic_pilot.SOUND_TIMING
        short = lambda end: self.shown(dict(text="it", start=end, end=2.7))[0].get("karaokeUnits") or []
        self.assertEqual([p["active"] for p in short(2.4)], ["f", "a", "ce"])                    # 50 ms can be seen
        self.assertEqual([p["active"] for p in short(2.37)], ["f", "ace"])                       # 20 ms cannot
        self.assertAlmostEqual(short(2.37)[-1]["end"], 2.37)
        parts = self.snapshot["words"][0]["presentation"]["sound"]
        rate = self.snapshot["masterRate"]
        self.assertEqual([p["text"] for p in acoustic_pilot.kept(parts, round(2.4 * rate), rate, "adaptive")], ["f", "ace"])       # and 50 ms cannot be read
        self.assertEqual(acoustic_pilot.kept(parts, round(2.01 * rate), rate, "sound"), [])      # nothing left to divide

    def test_a_counter_line_keeps_its_own_evidence(self):
        self.snapshot["words"].append({"text": "hey", "startSample": 115200, "endSample": 129600, "presentation": {"sound": [
            {"text": "h", "startSample": 115200, "endSample": 120000, "startKind": "published-word"},
            {"text": "ey", "startSample": 120000, "endSample": 129600, "startKind": "observed-internal"}]}})
        face, hey = self.shown(dict(text="hey", start=2.4, end=2.7))
        self.assertEqual([p["active"] for p in hey["karaokeUnits"]], ["h", "ey"])
        self.assertAlmostEqual(hey["karaokeUnits"][-1]["end"], 2.7)
        self.assertAlmostEqual(face["karaokeUnits"][-1]["end"], 2.4)

    def test_nothing_changes_without_an_overlap(self):
        words = [self.word, dict(text="it", start=2.5, end=2.7)]
        self.assertIs(acoustic_pilot.shown(self.snapshot, words, performance_timing.display(words)[0]), self.snapshot)


class FreshAcousticPilotTests(unittest.TestCase):

    def test_requires_matching_qualification_and_never_uses_archived_projection(self):
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            models = root / "acoustic-pilot-e24"
            models.mkdir()
            paths = {name: models / filename for name,filename in
                     [("spectral","e9-e10.json"),("ownership","ownership.json")]}
            paths.update(helper=root/"protokepilot",espeak=root/"espeak-ng")
            for name,path in paths.items():
                path.write_text(name)
            with patch.dict(acoustic_pilot.os.environ,{"PROTOKE_E24_MODELS":d}), \
                 patch.object(acoustic_pilot.shutil,"which",return_value=str(paths["espeak"])), \
                 patch.object(acoustic_pilot,"executable",return_value=str(paths["helper"])), \
                 patch.object(acoustic_pilot,"read_projection",side_effect=AssertionError("archive read")):
                args = (root/"audio.wav",None,root,[])
                state,projection = acoustic_pilot.prepare_fresh(*args)
                self.assertEqual(state["status"],"fallback")
                self.assertIsNone(projection)
                identity = acoustic_pilot.performance_timing.identity
                seal = dict(schema=acoustic_pilot.QUALIFICATION,projection=acoustic_pilot.FRESH,
                            policy=acoustic_pilot.POLICY,archiveParity=True,freshAudioParity=True,
                            identities={k:identity(p) for k,p in paths.items()})
                (models/"qualification.json").write_text(json.dumps(seal))
                self.assertIsNotNone(acoustic_pilot._fresh_assets(paths["helper"]))
                paths["ownership"].write_text("changed weights")
                self.assertEqual(acoustic_pilot.prepare_fresh(*args)[0]["status"],"fallback")

    def test_uses_unique_raw_prior_without_changing_published_word(self):
        published=[dict(text="Clocked",start=1.0,end=1.4,manual=True)]
        raw=[dict(text="clocks",start=1.01,end=1.4),dict(text="next",start=1.4,end=1.8)]
        prior,=acoustic_pilot._word_priors(published,raw,supplied=True)
        self.assertEqual((prior["text"],prior["recognised"],prior["supplied"]),("Clocked","clocks","Clocked"))
        self.assertTrue(prior["locked"])
        ambiguous,=acoustic_pilot._word_priors(published,raw+raw,supplied=True)
        self.assertIsNone(ambiguous["recognised"])


if __name__ == "__main__":
    unittest.main()
