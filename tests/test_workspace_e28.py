"""E28 workspace contract: live look edits never reach preparation."""
import unittest
from unittest import mock

import app


class LiveLookTests(unittest.TestCase):
    def test_live_keys_are_presentation_only(self):
        preparation = {"engine", "mwCmd", "separateVocals", "separationQuality", "keepVocalStem",
                       "stemMode", "acousticQuality", "format", "bpm", "lyricsFile", "reuseJson",
                       "outputDir", "renderer"}
        self.assertFalse(preparation & set(app.LIVE_LOOK_KEYS))
        # Every live key is a setting the renderer already understands.
        for key in app.LIVE_LOOK_KEYS:
            self.assertIn(key, app.SETTING_KEYS + app.AUTOMATION_KEYS + app.VISOR_KEYS + app.COMPOSITION_KEYS)

    def test_live_value_keeps_the_stored_type(self):
        self.assertTrue(app.live_value("font", "Avenir Next"))
        self.assertFalse(app.live_value("font", 12))
        self.assertTrue(app.live_value("lineCount", 1))
        self.assertFalse(app.live_value("lineCount", True))
        self.assertTrue(app.live_value("faceGlow", False))
        self.assertFalse(app.live_value("faceGlow", "no"))
        self.assertTrue(app.live_value("faceDials", {"eye": {}}))
        self.assertTrue(app.live_value("motionControls", None))

    def test_face_preset_dials_pass_through_untouched(self):
        # A saved preset (for example the crooked For Posting smile) must reach
        # the prepared song exactly as stored, never re-symmetrised.
        dials = {"mouth": {"cornerLeft": 0.37, "cornerRight": -0.12}, "eye": {"tilt": 0.05}}
        settings = app.normalise_settings({**app.DEFAULTS, "faceDials": dials})
        self.assertEqual(settings["faceDials"], dials)


class ExportedLookTests(unittest.TestCase):
    """What is exported or saved is the look on screen, previewed or not."""

    def post(self, action, payload, prepared):
        job = {"id": "job", "status": "review", "review": [{"state": "ready"}, {"state": "ready"}], "_prepared": prepared, "log": []}
        handler, answers = app.Handler.__new__(app.Handler), []
        handler._send = lambda status, body: answers.append((status, body))
        with mock.patch.dict(app.JOBS, {"job": job}), mock.patch.object(app.threading, "Thread"), \
                mock.patch.object(app, "direction_for"), mock.patch.object(app, "DIAGNOSTICS", None), \
                mock.patch.object(app.portable_project, "create", return_value="project.json") as create:
            handler.path = f"/api/studio/{action}"
            handler.studio_post({"jobId": "job", **payload})
        self.assertEqual(answers[0][0], 200, answers)
        return create

    def songs(self):
        return {index: {"settings": app.normalise_settings(dict(app.DEFAULTS)), "out_path": f"/nonexistent/{index}.mp4"} for index in (0, 1)}

    look = {"track": 0, "accent": "#123456", "font": "Avenir Next", "lineCount": 1, "faceVisor": "curved", "automationIntensity": 1.2}

    def test_an_export_uses_the_look_it_is_sent(self):
        for renderer in ("automatic", "compatibility"):
            songs = self.songs()
            self.post("render", {**self.look, "renderer": renderer}, songs)
            for key in ("accent", "font", "lineCount", "faceVisor", "automationIntensity"):
                self.assertEqual(songs[0]["settings"][key], self.look[key])
                self.assertEqual(songs[1]["settings"][key], app.DEFAULTS[key])
            self.assertEqual({song["settings"]["renderer"] for song in songs.values()}, {renderer})

    def test_an_export_without_an_open_song_keeps_every_look(self):
        songs = self.songs()
        songs[0]["settings"].update(accent="#00FF88", font="Georgia")
        self.post("render", {"renderer": "automatic"}, songs)
        self.assertEqual((songs[0]["settings"]["accent"], songs[0]["settings"]["font"]), ("#00FF88", "Georgia"))

    def test_leaving_a_song_keeps_its_look(self):
        songs = self.songs()
        self.post("look", self.look, songs)
        self.assertEqual(songs[0]["settings"]["accent"], "#123456")
        self.assertEqual(songs[1]["settings"]["accent"], app.DEFAULTS["accent"])
        self.post("look", {**self.look, "track": 7}, songs)

    def test_opening_a_song_returns_its_whole_look(self):
        self.assertTrue(set(app.LIVE_LOOK_KEYS + app.VISOR_KEYS) <= set(app.SETTING_KEYS))

    def test_a_saved_project_uses_the_look_it_is_sent(self):
        create = self.post("project-save", {**self.look, "destination": "/nonexistent/Project"}, self.songs())
        self.assertEqual(create.call_args.args[2]["accent"], "#123456")


class NativeRulesMirrorTests(unittest.TestCase):
    """The native workspace rules must classify keys exactly as app.py does."""

    @staticmethod
    def swift_list(name):
        import re
        from pathlib import Path
        source = (Path(__file__).resolve().parents[1] / "macos/Sources/ProtokeCore/WorkspaceRules.swift").read_text()
        body = re.search(rf"static let {name} = (?:\w+ \+ )*\[(.*?)\]", source, re.S).group(1)
        return re.findall(r'"([^"]+)"', body)

    def test_live_and_visor_keys_match(self):
        self.assertEqual(self.swift_list("focusKeys"), list(app.FOCUS_KEYS))
        self.assertEqual(self.swift_list("barKeys") + self.swift_list("effectKeys") + self.swift_list("focusKeys") + self.swift_list("liveLookKeys"), list(app.LIVE_LOOK_KEYS))
        self.assertEqual(self.swift_list("visorKeys"), list(app.VISOR_KEYS))

    def test_direction_keys_are_settings_and_never_live(self):
        direction = set(self.swift_list("directionKeys"))
        self.assertFalse(direction & set(app.LIVE_LOOK_KEYS))
        self.assertTrue(direction <= set(app.SETTING_KEYS))


if __name__ == "__main__":
    unittest.main()
