import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import karaoke_timing
import lyrics_engine


class KaraokeTimingTests(unittest.TestCase):
    def setUp(self):
        self.words = [{"text": "Cafe\u0301!", "start": 1.0, "end": 1.9},
                      {"text": "locked", "start": 2.0, "end": 2.6, "manual": True}]
        self.entry = {"index": 0, "text": self.words[0]["text"], "baselineMicroseconds": [1000000,1900000],
                      "baselineReliable":True,"baselineManual":False,"approvedStart":1.04,
                      "syllables":[{"text":"Ca", "graphemes":["C","a"],"start":1.12,"end":1.39},
                                   {"text":"fe\u0301!","graphemes":["f","e\u0301","!"],"start":1.41,"end":1.89}]}

    def test_syllables_and_approved_onset_keep_source_and_graphemes(self):
        original = [dict(word) for word in self.words]
        result, lines = karaoke_timing.project_timeline(self.words, [self.words],
            {"mode":"progressive", "words":[self.entry]}, 4.0)
        self.assertEqual(self.words, original)
        self.assertEqual(result[0]["start"],1.04)
        self.assertEqual(result[0]["end"],1.9)
        self.assertIs(result[0],lines[0][0])
        self.assertIn("fe\u0301", [cue["active"] for cue in result[0]["karaokeUnits"]])

    def test_stale_manual_or_untimed_words_retain_authority(self):
        protected = [dict(self.words[0], manual=True), dict(self.words[1], manualUntimed=True)]
        other = dict(self.entry,index=1,text="locked",baselineManual=True,baselineMicroseconds=[2000000,2600000])
        result,_ = karaoke_timing.project_timeline(protected,[protected],{"mode":"syllable","words":[self.entry,other]},4.0)
        self.assertIs(result,protected)

    def test_unsupported_mapping_uses_word_fallback(self):
        overlay = {"mode":"syllable","words":[dict(self.entry,syllables=[{"text":"C","start":1.1,"end":1.8}])]}
        result,lines = karaoke_timing.project_timeline(self.words,[self.words],overlay,4.0)
        self.assertNotIn("karaokeUnits",result[0])
        document = lyrics_engine.build_ass([{"words":lines[0],"start":1,"end":2.6}],{})
        self.assertIn("Cafe\u0301!",document)

    def test_report_from_a_different_recording_does_not_apply(self):
        with tempfile.TemporaryDirectory() as location:
            audio = Path(location)/"voice.wav"
            audio.write_bytes(b"first audio")
            report = audio.with_suffix(".phonetics.json")
            meta = {"version":1,"mode":"syllable","words":[self.entry],
                    "audioSHA256":hashlib.sha256(audio.read_bytes()).hexdigest()}
            report.write_text(json.dumps({"karaoke":meta}))
            self.assertEqual(karaoke_timing.read_overlay(audio),meta)
            audio.write_bytes(b"different audio")
            self.assertIsNone(karaoke_timing.read_overlay(audio))
