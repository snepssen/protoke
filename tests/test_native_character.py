"""The studio's use of the native character compiler and its fallback."""
import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest
from unittest import mock

import app
import face_performance
import face_presets
import face_render
import face_visor
import native_character
from face_audio import VocalTrack

REAL_TOOL = os.environ.get("PROTOKE_DIRECTOR_CLI")
WORDS = [dict(text="maybe", start=.4, end=.9), dict(text="fire", start=1., end=2.1),
         dict(text="held", start=2.3, end=2.6, manual=True), dict(text="lost", start=2.7, end=2.9, timing_reliable=False)]


def song():
    dials = face_presets.from_expression("visor")
    dials["mouth"].update(skew=.42, curve=.62, jag=.42, aperture=0.)
    levels = [.8 if 20 <= i < 160 else 0. for i in range(200)]
    return dials, VocalTrack(levels, levels)


def track(settings, native_surface, tool, change=None):
    """The files the service writes, and the reuse entry for a later size."""
    dials, vocals = song()
    settings = {**app.DEFAULTS, "face": True, "faceDials": dials, "faceStyle": "matrix", **settings}
    app.normalise_settings(settings)
    with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": tool or ""}):
        words = Path(folder) / "words.json"
        words.write_text(json.dumps({"lines": [{"words": WORDS}]}))
        flat, reuse, files = Path(folder) / "face.ass", {}, []
        for look in ({}, change or {}):
            count, performer = app.build_face_track(
                {"log": []}, str(Path(folder) / "missing.wav"), str(words), str(flat), {**settings, **look}, "landscape", tempo=110,
                beat_phase=.1, vocals=vocals, native_surface=native_surface, reuse=reuse)
            visor = Path(face_visor.path_for(flat))
            files.append((count, performer.summary(), flat.read_bytes(), visor.read_bytes() if visor.exists() else None))
        return files, reuse


class NativeCharacterTests(unittest.TestCase):
    def tool(self, folder, answer):
        path = Path(folder) / "protoke"
        path.write_text(f"#!/bin/sh\n[ \"$1\" = character ] || exit 9\ncat >/dev/null\n{answer}\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return str(path)

    def test_failing_or_malformed_tool_gives_the_python_track(self):
        with tempfile.TemporaryDirectory() as folder:
            for settings, surface in (({"faceVisor": "curved"}, True), ({"faceVisor": "flat"}, False),
                                      ({"faceVisor": "flat", "visorPerformance": "performer"}, False)):
                reference = track(settings, surface, None, {"faceScale": .41})[0]
                for answer in ("exit 2", "echo no", "echo '{}'", """echo '{"segments": [[0]], "drawings": []}'"""):
                    with self.subTest(settings=settings, answer=answer):
                        self.assertEqual(track(settings, surface, self.tool(folder, answer), {"faceScale": .41})[0], reference)

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_drum_and_bass_stems_are_arrays(self):
        import numpy
        drums = {"role": "drums", "features": {"intensity": numpy.array([0, .1, .9, .2])}, "offsetUs": 0}
        evidence = {"stepUs": 100_000, "sources": {"drums": drums, "bass": {"role": "bass", "features": {}}}}
        cues = face_performance.Cues(song()[1], evidence=evidence)
        self.assertGreater(cues.at(.25)[-1], .9)
        self.assertEqual(len(native_character.cues_row(cues)["stems"]), 1)

    def test_unsupported_inputs_are_left_to_python(self):
        dials, vocals = song()
        resting = face_presets.to_face(dials)
        with mock.patch.object(native_character.native_director, "available", return_value=True):
            class Scripted:
                rate = 48000
            self.assertIsNone(native_character.visor(resting, WORDS, 3, {}, Scripted(), (100, 0, 1.)))
            vocals.levels = [None]
            self.assertIsNone(native_character.flat(resting, WORDS, 3, .5, None, vocals=vocals))

    def test_header_is_appended_as_json_dump_would_write_it(self):
        motion = {"schema": "protoke.visor/1", "frames": [], "bounds": [1., 2.]}
        header = {"color": [.5, 1.], "glow": True}
        self.assertEqual(native_character.Track(json.dumps(motion)).with_header(header), json.dumps({**motion, **header}))

    @unittest.skipUnless(REAL_TOOL and os.path.isfile(REAL_TOOL), "PROTOKE_DIRECTOR_CLI names no tool")
    def test_real_tool_writes_the_same_files_as_python(self):
        for settings, surface in (({"faceVisor": "curved"}, True), ({"faceVisor": "curved", "visorPerformance": "party"}, True),
                                  ({"faceVisor": "flat"}, False), ({"faceVisor": "flat", "faceStyle": "solid"}, False),
                                  ({"faceVisor": "flat", "visorPerformance": "performer"}, False)):
            for change in ({"faceScale": .41}, {"faceColor": "#38E1FF", "faceGlow": False}):
                with self.subTest(settings=settings, change=change):
                    with mock.patch.object(face_performance, "Performance", side_effect=AssertionError("built in Python")), \
                            mock.patch.object(face_render, "face_motion", side_effect=AssertionError("built in Python")):
                        native, reuse = track(settings, surface, REAL_TOOL, change)
                    self.assertIsInstance(reuse["flat"], native_character.FlatMotion)
                    self.assertEqual(native, track(settings, surface, None, change)[0])


if __name__ == "__main__":
    unittest.main()
