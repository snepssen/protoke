"""The character track does not depend on lyric-only look settings.

The live preview reuses the face track while its identity is unchanged, and
that identity leaves out app.LYRIC_ONLY_KEYS. Each of those keys is changed
here, and the flat .ass track and the curved visor track must stay
byte-identical. A key that changes the face must stay in the identity.
"""
import copy
import json
import tempfile
import unittest
from pathlib import Path

import app

WORDS = [dict(text=t, start=s, end=s + .35) for t, s in
         (("maybe", .4), ("one", .9), ("more", 1.3), ("time", 2.1), ("for", 2.6), ("me", 3.0))]

CHANGED = {
    "font": "Avenir Next", "sizeMode": "large", "smartSize": False, "spacing": 7,
    "lyricPosition": "center", "lineGap": 1.9, "lineCount": 1, "active": "#FF4FA3",
    "inactive": "#202020", "activeColors": ["#FF0000", "#00FF00"], "lyricPalette": "mono",
    "effectColors": ["#123456"], "waveform": "bars", "motionControls": {"lyrics": .2},
    "partyEffect": "sparkle",
    "lyricDisplay": "focus", "focusX": .3, "focusY": .4, "focusAlign": "left", "focusSize": .2, "focusAhead": "segments",
    "focusCount": 5, "focusFlow": "vertical", "focusNextPlace": "below", "focusWidth": .6, "focusNextX": .1, "focusNextY": -.2, "focusNextSize": .6, "focusSpacing": .8, "focusOpacity": .4, "focusLinger": .5,
    "directorBarHeight": .9, "directorBarBaseline": .5, "directorBarReach": 1.1,
    "directorMotion": True, "directorAbsurdity": .7, "directorEffects": {"glow": {"on": False, "amount": 1.0}}, "extremeMode": True,
}


def tracks(settings):
    with tempfile.TemporaryDirectory() as folder:
        transcript = Path(folder) / "words.json"
        transcript.write_text(json.dumps({"lines": [{"words": WORDS}]}))
        flat = Path(folder) / "face.ass"
        job = {"log": []}
        app.build_face_track(job, str(Path(folder) / "missing.wav"), str(transcript), str(flat),
                             copy.deepcopy(settings), "landscape", tempo=110, beat_phase=.1,
                             native_surface=app.curved_visor(settings))
        visor = Path(str(flat).removesuffix(".ass") + ".visor.json")
        return flat.read_bytes(), visor.read_bytes() if visor.exists() else None


class FaceIdentityTests(unittest.TestCase):
    def base(self, **extra):
        settings = dict(app.DEFAULTS)
        settings.update(face=True, faceStyle="matrix", faceExpression="For posting", **extra)
        app.normalise_settings(settings)
        return settings

    def test_every_changed_value_is_a_lyric_only_key(self):
        self.assertEqual(set(CHANGED), set(app.LYRIC_ONLY_KEYS))
        self.assertTrue(set(app.LYRIC_ONLY_KEYS) <= set(app.LIVE_LOOK_KEYS))
        self.assertNotIn("accent", app.LYRIC_ONLY_KEYS)  # the face colour falls back to it

    def check(self, settings):
        reference = tracks(settings)
        self.assertTrue(reference[0])
        for key, value in CHANGED.items():
            with self.subTest(key=key):
                changed = dict(settings, **{key: value})
                self.assertEqual(app.face_settings(changed), app.face_settings(settings))
                self.assertEqual(tracks(changed), reference)

    def test_flat_matrix_track_ignores_lyric_keys(self):
        self.check(self.base(faceVisor="flat"))

    def test_curved_matrix_track_ignores_lyric_keys(self):
        settings = self.base(faceVisor="curved")
        self.assertTrue(app.curved_visor(settings))
        self.assertTrue(tracks(settings)[1])  # the native visor track is compared too
        self.check(settings)

    def test_face_keys_still_change_the_identity_and_track(self):
        settings = self.base(faceVisor="flat")
        reference = tracks(settings)
        for key, value in (("faceColor", "#38E1FF"), ("faceGlow", not settings.get("faceGlow", True)),
                           ("accent", "#00FF88"), ("faceScale", .41)):
            with self.subTest(key=key):
                changed = dict(settings, **{key: value})
                if key == "accent":
                    changed["faceColor"] = None
                    settings_without = dict(settings, faceColor=None)
                    self.assertNotEqual(tracks(changed), tracks(settings_without))
                else:
                    self.assertNotEqual(tracks(changed), reference)
                self.assertNotEqual(app.face_settings(changed), app.face_settings(settings))


class Cues:
    rate = 44100

    def at(self, time):
        voiced = any(w["start"] <= time < w["end"] for w in WORDS)
        return (.7 if voiced else 0., voiced, 0., 0., .9, 210. if voiced else 0., 0., "voiced", .8, 0.)


class VisorMotionTests(unittest.TestCase):
    """The preview recombines cached motion with a fresh header."""

    def settings(self, **extra):
        settings = dict(app.DEFAULTS)
        settings.update(face=True, faceStyle="matrix", faceVisor="curved", faceExpression="For posting", **extra)
        app.normalise_settings(settings)
        return settings

    def performance(self, settings):
        import face_performance, face_presets
        resting = face_presets.resolve(settings.get("faceDials"), settings.get("faceExpression"))
        return face_performance.Performance(resting, WORDS, 4., settings, Cues(), (110, .1, 1.))

    def test_header_edits_reuse_motion_exactly(self):
        import face_visor
        base = self.settings()
        motion = face_visor.compile_motion(self.performance(base), base)
        config = self.performance(base).config
        layout = {"plan": {"layout": {"visor": [.31, .27, .48]}, "scenes": []}}
        for change in ({"faceColor": "#38E1FF"}, {"faceGlow": False}, {"facePlacement": "lower"},
                       {"faceScale": .41}, {"faceColor": None, "accent": "#00FF88"}):
            for direction in (None, layout):
                with self.subTest(change=change, direction=bool(direction)):
                    edited = app.placed_face_settings(dict(base, **change), direction)
                    fresh = face_visor.compile_track(self.performance(edited), edited)
                    reused = {**motion, **face_visor.header(config, edited)}
                    self.assertEqual(json.dumps(reused), json.dumps(fresh))
                    self.assertEqual(app.visor_motion_identity(WORDS, dict(base, **change), direction),
                                     app.visor_motion_identity(WORDS, base, direction))

    def test_motion_identity_follows_animation_inputs(self):
        base = self.settings()
        reference = app.visor_motion_identity(WORDS, base, None)
        for change in ({"visorControls": {"eyes": .2}}, {"visorSeed": 7}, {"faceBlink": 9.},
                       {"faceColumns": 48}, {"visorPerformance": "performer"},
                       {"faceExpression": "Neutral"}):
            with self.subTest(change=change):
                self.assertNotEqual(app.visor_motion_identity(WORDS, dict(base, **change), None), reference)
        scenes = {"plan": {"scenes": [{"start": 0., "character": {"energy": .4}}]}}
        self.assertNotEqual(app.visor_motion_identity(WORDS, base, scenes), reference)
        self.assertNotEqual(app.visor_motion_identity(WORDS[:-1], base, None), reference)


class FlatMotionTests(unittest.TestCase):
    """The preview renders cached flat-face motion with a new look."""

    def test_reused_flat_motion_equals_fresh_build(self):
        for style in ("matrix", "solid"):
            for performer in ("classic", "performer"):
                settings = dict(app.DEFAULTS)
                settings.update(face=True, faceStyle=style, faceVisor="flat", faceExpression="For posting",
                                visorPerformance=performer)
                app.normalise_settings(settings)
                base = tracks_with(settings, {})
                cached = base[1]["flat"]
                for change in ({"faceColor": "#38E1FF"}, {"faceGlow": False}, {"facePlacement": "lower"},
                               {"faceScale": .41}, {"faceColor": None, "accent": "#00FF88"}):
                    with self.subTest(style=style, performer=performer, change=change):
                        edited = dict(settings, **change)
                        fresh = tracks_with(edited, {})[0]
                        reused = tracks_with(edited, {"flat": cached})
                        self.assertEqual(reused[0], fresh)
                        self.assertIs(reused[1]["flat"], cached)
                        self.assertEqual(app.visor_motion_identity(WORDS, edited, None),
                                         app.visor_motion_identity(WORDS, settings, None))


def tracks_with(settings, reuse):
    with tempfile.TemporaryDirectory() as folder:
        transcript = Path(folder) / "words.json"
        transcript.write_text(json.dumps({"lines": [{"words": WORDS}]}))
        flat = Path(folder) / "face.ass"
        app.build_face_track({"log": []}, str(Path(folder) / "missing.wav"), str(transcript), str(flat),
                             copy.deepcopy(settings), "landscape", tempo=110, beat_phase=.1, reuse=reuse)
        return flat.read_bytes(), reuse


if __name__ == "__main__":
    unittest.main()
