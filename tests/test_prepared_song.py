import importlib.util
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
import audio_visuals  # noqa: E402
import lyric_sync  # noqa: E402
import native_project  # noqa: E402
import party_motion  # noqa: E402
import portable_project  # noqa: E402
import prepared_song  # noqa: E402

LINES = [[{"text": "sing", "start": .1, "end": .3}, {"text": "żółć", "start": .4, "end": .8}]]


class PreparedSongTests(unittest.TestCase):
    """A saved song opens as it was approved, or is prepared again. It is never guessed at."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(os.path.realpath(folder.name))
        self.audio = self.root / "Song. one.wav"
        with wave.open(str(self.audio), "wb") as out:
            out.setnchannels(1)
            out.setsampwidth(2)
            out.setframerate(8000)
            out.writeframes(b"\0\1" * 8000)
        self.job = self.root / "job"
        self.job.mkdir()
        cover = self.root / "Art.png"
        cover.write_bytes(b"art")
        words = self.root / "Song. one.words.json"
        words.write_text(json.dumps(LINES[0]))
        self.prepared = dict(
            audio=str(self.audio), cover=str(cover), name="Song. one", out_dir=str(self.root), out_path=str(self.root / "Song.mp4"),
            companions={"cover": str(cover), "lyrics": None, "vocals": None}, transcript=str(self.job / "gone.json"),
            settings=app.normalise_settings({**app.DEFAULTS, "accent": "#123456"}), duration=1.0, reference="Pasted lyrics", lyrics=None,
            draft=lyric_sync.Draft(self.root / "Song. one.sync.json", LINES, 1.0), colour_seed=4_000_000_000, rawTranscript=str(words),
            defaultCover=False, evidence=None, acoustic=None, folder=str(self.job), mix=str(self.job / "mix.wav"), artwork=str(cover),
            stages=[], analysis=audio_visuals.Analysis(1.0, [.1 + i / 7 for i in range(90)], [], [(i / 3, i / 9) for i in range(60)], [.5], 3,
                                                       party_motion.Plan((.5,), None)))

    def save(self, name="Project", **options):
        document = prepared_song.write(self.prepared, self.job)
        return portable_project.create(self.root / name, self.prepared, self.prepared["settings"], document=document, **options)

    def reopen(self, manifest, payload=None, **track):
        item, = app.studio_inputs({"tracks": [{"project": str(manifest), **track}], "recognise": True})
        work = Path(tempfile.mkdtemp(dir=self.root))
        self.job_log = {"log": []}
        settings = app.studio_settings(payload or {})
        settings["reuseJson"] = (payload or {}).get("reuseJson", True)
        with mock.patch.object(app, "prepare_cover", lambda cover, *_: cover), mock.patch.object(app.audio_visuals, "decode_wav"), \
                mock.patch.object(app, "analyse_track", lambda *_: self.prepared["analysis"]):
            return app.reopened(self.job_log, item, settings, str(work))

    def test_numbers_come_back_bit_for_bit(self):
        again = prepared_song.read(prepared_song.write(self.prepared, self.job))
        self.assertEqual(again["analysis"], self.prepared["analysis"])
        self.assertEqual(again["colour_seed"], 4_000_000_000)
        self.assertEqual(again["draft"].source, self.prepared["draft"].source)

    def test_an_opened_project_is_the_saved_song(self):
        again = self.reopen(self.save())
        self.assertEqual(again["draft"].lines, LINES)
        self.assertEqual(again["settings"]["accent"], "#123456")
        self.assertEqual(again["colour_seed"], 4_000_000_000)
        self.assertEqual(Path(again["audio"]).parent, self.root / "Project")

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_an_opened_project_can_be_exported(self):
        opened = self.reopen(self.save())
        with mock.patch.object(app, "render_video", return_value=[]) as render, mock.patch.object(app, "usage_store"):
            app.render_item(self.job_log, opened)
        self.assertEqual([word["text"] for word in render.call_args.kwargs["lyric_words"]], ["sing", "żółć"])
        self.assertIn("sing", Path(render.call_args.args[3]).read_text())

    def test_the_pilots_evidence_survives_opening_and_saving_again(self):
        (self.job / prepared_song.OWNERSHIP).write_text('{"analysis": {"kept": 1}}')
        self.prepared["acousticPilot"] = {"status": "ready"}
        manifest = self.save()
        with mock.patch.object(app, "ANALYSIS_KEYS", ()):
            opened = self.reopen(manifest, {"acousticPilot": True})
        self.assertEqual((Path(opened["folder"]) / prepared_song.OWNERSHIP).read_text(), '{"analysis": {"kept": 1}}')

    def test_the_analysis_of_replaced_artwork_is_not_saved(self):
        other = self.root / "Other.png"
        other.write_bytes(b"other")
        self.prepared["_directorArtwork"] = ((str(other), app.artwork.input_identity(str(other))), {"source": {"width": 3}})
        self.assertNotIn("_directorArtwork", self.reopen(self.save()))

    def test_compatibility_draws_the_background_of_the_composition(self):
        for frame, framing in ((None, "cover"), ([0, 0, 1, 1], "fit")):
            direction = {"plan": {"still": True, "layout": {"artFrame": frame, "framing": framing}}}
            with mock.patch.multiple(app, FFMPEG="ffmpeg", audio_duration=mock.Mock(return_value=1), encode_video=mock.DEFAULT, support_event=mock.DEFAULT,
                                     neutral_artwork=mock.Mock(return_value="black"), prepare_cover=mock.Mock(side_effect=lambda source, *_, framing=None: (source, framing))) as used:
                app.render_video({"log": []}, "song.wav", "art", "a.ass", "out.mp4", direction=direction, settings={**app.DEFAULTS, "renderer": "compatibility", "director": False})
            self.assertEqual(used["encode_video"].call_args.args[2], ("art" if frame else "black", framing))

    def test_hand_timing_is_read_beside_the_song(self):
        manifest = self.save()
        draft = self.reopen(manifest)["draft"]
        self.assertEqual(draft.path, manifest.parent / "Song. one.sync.json")
        lyric_sync.write_json(draft.path, {"source": draft.source, "edits": {"1": [.45, .85]}})
        self.assertEqual(self.reopen(manifest)["draft"].resolved()[0][1]["start"], .45)

    def test_anything_new_to_analyse_is_prepared_again(self):
        manifest = self.save()
        other = self.root / "other.txt"
        other.write_text("other words")
        for payload, track in (({"reuseJson": False}, {}), ({"visualOverride": True, "stemMode": "two-stem"}, {}),
                               ({"visualOverride": True, "automationPreset": "cinematic"}, {}),
                               ({}, {"lyrics": str(other)}), ({}, {"lyricsText": "other words"})):
            with self.subTest(payload=payload, track=track):
                self.assertIsNone(self.reopen(manifest, payload, **track))
        (manifest.parent / "Song. one.words.json").write_text("[]")
        self.assertIsNone(self.reopen(manifest))

    def test_a_look_alone_does_not_analyse_again(self):
        self.assertEqual(self.reopen(self.save(), {"visualOverride": True, "accent": "#abcdef"})["settings"]["accent"], "#abcdef")

    def test_damage_is_noticed_and_the_project_still_opens(self):
        def edit(change):
            def apply(folder):
                document = json.loads((folder / "Song.json").read_text())
                change(document)
                (folder / "Song.json").write_text(json.dumps(document))
                manifest = folder.parent / portable_project.MANIFEST
                data = json.loads(manifest.read_text())
                data["assets"]["prepared"]["sha256"] = app.performance_timing.identity(folder / "Song.json")
                manifest.write_text(json.dumps(data))
            return apply
        damage = {
            "gone": shutil.rmtree, "half": lambda f: (f / "Song.json").write_bytes((f / "Song.json").read_bytes()[:900]),
            "numbers": lambda f: (f / "Arrays.bin").write_bytes(b"\0" * (f / "Arrays.bin").stat().st_size),
            "no numbers": lambda f: (f / "Arrays.bin").unlink(),
            "newer": edit(lambda d: d.update(schema="protoke.prepared-song/2")), "a section": edit(lambda d: d.pop("music")),
            "outside": edit(lambda d: d["media"].update(cover={"$file": "../../Art.png"})),
            "absolute": edit(lambda d: d["media"].update(cover={"$path": "/etc/hosts"})),
            "unknown": edit(lambda d: d["media"].update(cover={"$asset": "nothing"})),
            "range": edit(lambda d: d["music"]["analysis"]["waveform"].update({"$array": 10**9})),
            "a list": edit(lambda d: d.update(files=[]))}
        for name, apply in damage.items():
            with self.subTest(name):
                manifest = self.save(name)
                apply(manifest.parent / "Prepared")
                self.assertIsNone(self.reopen(manifest))
                self.assertIn("Preparing this project again", self.job_log["log"][-1])

    def test_a_document_never_runs_anything(self):
        path = prepared_song.write(self.prepared, self.job)
        path.write_bytes(b"cos\nsystem\n(S'touch ran'\ntR.")
        with self.assertRaises(prepared_song.Unsupported):
            prepared_song.read(path)

    def test_an_interrupted_write_keeps_the_earlier_document(self):
        path = prepared_song.write(self.prepared, self.job)
        self.prepared["analysis"].waveform[0] = 9.0
        with mock.patch.object(lyric_sync, "write_json", side_effect=OSError("full")), self.assertRaises(OSError):
            prepared_song.write(self.prepared, self.job)
        self.assertEqual(prepared_song.read(path)["analysis"].waveform[0], .1)

    def test_a_project_that_refers_to_its_files_opens_too(self):
        manifest = self.save(packed=False)
        self.assertEqual(self.reopen(manifest)["audio"], str(self.audio))
        self.assertNotIn(str(self.root), (manifest.parent / "Prepared/Song.json").read_text())

    def test_an_unknown_field_is_an_error_here_and_not_a_loss_there(self):
        self.prepared["newThing"] = 1
        with self.assertRaisesRegex(TypeError, "newThing"):
            prepared_song.write(self.prepared, self.job)

    @unittest.skipUnless(os.environ.get("PROTOKE_DIRECTOR_CLI"), "needs the native tool")
    def test_both_writers_write_the_same_files(self):
        document = prepared_song.write(self.prepared, self.job)
        for packed in (True, False):
            folders = [self.root / f"{name}{packed}" for name in ("python", "native")]
            portable_project.create_here(folders[0], self.prepared, {}, [], packed=packed, document=document)
            self.assertIsNotNone(native_project.create(folders[1], self.prepared, {}, [], packed=packed, include_evidence=False,
                                                       direction=None, document=document))
            one, two = ({str(p.relative_to(f)): p.read_bytes() for p in f.rglob("*") if p.is_file()} for f in folders)
            self.assertEqual(one, two)


if __name__ == "__main__":
    unittest.main()
