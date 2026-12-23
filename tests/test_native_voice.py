"""The studio's use of the native voice measurements and their fallback."""
import importlib.util
import math
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest import mock

import app
import native_voice
import performance_evidence
import platform_support
import video_effects
from face_audio import VocalTrack
from tests.test_audio_decode import write_song
from tests.test_performance_evidence import fixture

TOOL = os.environ.get("PROTOKE_DIRECTOR_CLI")
FFMPEG = platform_support.find_ffmpeg()
FIELDS = ("times", "levels", "strengths", "activity", "attack", "release", "continuity", "light", "noise", "classes", "_groove")
real_tool = unittest.skipUnless(TOOL and os.path.isfile(TOOL), "PROTOKE_DIRECTOR_CLI names no tool")


def structure():
    count = 11
    return dict(grid=.1, events=[dict(kind="beat", time=i * .25) for i in range(5)] + [dict(kind="transition", time=.5, subtype="lift")],
                tempo=dict(bpm=240, local=[dict(time=0., bpm=240., confidence=.8)]),
                sections=[dict(start=0., tags={}), dict(start=.5, tags={"quiet": .7})],
                channels={k: [.1 * i for i in range(count)] for k in ("energy", "bass", "drums", "vocalPitch")})


def musical():
    import numpy as np
    wave = np.array([abs(math.sin(i / 7)) for i in range(150)], dtype=np.float32)
    source = dict(id="vocals", role="vocals", offsetUs=12_345, features=dict(intensity=wave, activity=wave[::-1]))
    return dict(stepUs=20_000, durationUs=3_100_000, sources={"vocals": source})


def without_tool():
    return mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": ""})


class NativeVoiceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def tool(self, answer):
        path = self.folder / "protoke"
        path.write_text(f"#!/bin/sh\n[ \"$1\" = voice ] || exit 9\n{answer}\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": str(path)})

    @real_tool
    def test_impossible_times_are_refused_by_both(self):
        for damage in (lambda t: t["events"][0].update(end=1e308), lambda t: t["channels"].update(hop=1e-310)):
            timeline = fixture()
            damage(timeline)
            self.assertIsNone(native_voice.evidence(timeline, False, None))
            self.assertIsNone(performance_evidence.project(timeline, True))

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_the_whole_track_tempo_stays_in_python(self):
        with self.tool("echo '{\"bpm\": 1, \"phase\": 0, \"confidence\": 0}'"):
            self.assertIsNone(native_voice.tempo("song.wav", None))
            self.assertEqual(native_voice.tempo("song.wav", 90), (1, 0, 0))

    def fields(self, structure=None):
        track = performance_evidence.project(fixture(), True, None, structure)
        return [getattr(track, key) for key in FIELDS]

    def shared(self):
        prepared = dict(evidence=musical(), settings=dict(faceVocals=True))
        track = app.evidence_for_visor({"log": []}, prepared)
        return track.levels, track.strengths, track.threshold

    @real_tool
    def test_native_evidence_is_the_python_evidence(self):
        with mock.patch.object(performance_evidence.Evidence, "_measure", side_effect=AssertionError("Python measured")):
            native = self.fields(structure())
            voice = native_voice.shared(musical(), musical()["sources"]["vocals"])
        with without_tool():
            self.assertEqual(native, self.fields(structure()))
            self.assertEqual(voice, self.shared()[:2])
        self.assertTrue(native[-1])
        self.assertIsInstance(native[0][0], int)

    @unittest.skipUnless(TOOL and FFMPEG and sys.platform == "darwin", "needs the native tool and FFmpeg")
    def test_native_listening_is_the_python_listening(self):
        song = self.folder / "Song.wav"
        write_song(song)
        for isolated in (False, True):
            self.assertIsNotNone(native_voice.measure(song, isolated))
            native = VocalTrack.measure(song, FFMPEG, isolated)
            with without_tool():
                self.assertEqual(vars(native), vars(VocalTrack.measure(song, FFMPEG, isolated)))
        self.assertIsNotNone(native_voice.tempo(song, 90))
        native = video_effects.estimate_tempo(song, FFMPEG)
        with without_tool():
            self.assertEqual(native, video_effects.estimate_tempo(song, FFMPEG))

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_a_failing_or_malformed_tool_leaves_the_work_to_python(self):
        with without_tool():
            expected, voice = self.fields(structure()), self.shared()
        for answer in ("exit 2", "echo no", "echo null", "echo '{}'", """echo '{"levels": "AAAA", "strengths": ""}'""",
                       """echo '{"levels": "AAAAAAAA8D8=", "strengths": ""}'"""):
            with self.subTest(answer=answer), self.tool("[ \"$3\" = - ] && cat >/dev/null\n" + answer):
                self.assertEqual(self.fields(structure()), expected)
                self.assertEqual(self.shared(), voice)
                self.assertIsNone(native_voice.measure("song.wav", False))
                self.assertIsNone(native_voice.tempo("song.wav", 90))

    @real_tool
    def test_a_broken_timeline_is_refused_either_way(self):
        for change in (dict(f0=[None] * 100), dict(level=["loud"] * 100)):
            timeline = fixture()
            timeline["channels"].update(change)
            self.assertIsNone(native_voice.evidence(timeline, False, None))
            self.assertIsNone(performance_evidence.project(timeline, True))
        broken = structure()
        broken["channels"]["bass"] = []
        self.assertIsNone(performance_evidence.project(fixture(), True, None, broken))


if __name__ == "__main__":
    unittest.main()
