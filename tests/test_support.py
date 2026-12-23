import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import diagnostics
import implementations
import lyric_sync
import portable_project
import render_composition


class SupportTests(unittest.TestCase):
    def test_preview_and_saved_zip_contain_only_allowlisted_data(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            session = diagnostics.Session(root)
            try:
                fake_media = root / "private-token.wav"
                fake_media.write_bytes(b"SECRET_AUDIO")
                session.remember_project(fake_media)
                session.event("RENDER.DEVICE_LOST", renderer="webgpu", cause="RENDER.SHADER")
                caps = {"backend": "webgpu", "ready": True, "renderer": {
                    "name": "Apple M1", "driver": "/Users/Private Person/key.txt", "driverInfo": "https://local.secret"},
                    "problem": "Bearer PRIVATE_AUTH_TOKEN"}
                result = session.snapshot(caps, {"tools": {"FFmpeg": "8.0"}})
                target = root / "diagnostic.zip"
                session.save(result["snapshot"], target)
                with ZipFile(target) as bundle:
                    self.assertEqual(set(bundle.namelist()), {"diagnostic.json", "summary.txt", "reproduction.md"})
                    self.assertEqual(bundle.read("diagnostic.json").decode(), result["reportJSON"])
                    content = b"\n".join(bundle.read(name) for name in bundle.namelist())
                for value in (b"SECRET_AUDIO", b"key.txt", b"PRIVATE_AUTH_TOKEN", b"local.secret",
                              str(root).encode(), b"private-token.wav"):
                    self.assertNotIn(value, content)
                self.assertIn(b"RENDER.DEVICE_LOST", content)
                self.assertEqual(result["report"]["events"][-1]["causedBy"], "RENDER.SHADER")
                with self.assertRaises(FileExistsError):
                    session.save(result["snapshot"], target)
            finally:
                session.close()

    def test_active_session_and_preceding_interruption(self):
        with tempfile.TemporaryDirectory() as directory:
            first = diagnostics.Session(directory)
            first.event("PREVIEW.RENDER_FAILED")
            later = diagnostics.Session(directory)
            self.assertFalse(later.recovery)
            later.close()
            # Simulate the OS releasing the lock without the normal shutdown record.
            first.handle.close()
            newer = diagnostics.Session(directory)
            newer.close()
            self.assertFalse(newer.recovery)
            later.log.unlink()
            newer.log.unlink()
            recovered = diagnostics.Session(directory)
            self.assertTrue(recovered.recovery)
            self.assertEqual(recovered.previous[0]["code"], "PREVIEW.RENDER_FAILED")
            recovered.close()

    def test_candidate_list_is_not_a_valid_hardware_trial(self):
        with patch.object(render_composition, "hardware_candidates",
                          return_value=[("h264_nvenc", [], [], "yuv420p")]), \
                patch.object(render_composition, "listed_encoders", return_value={"h264_nvenc"}), \
                patch.object(render_composition.subprocess, "run", side_effect=OSError):
            result = render_composition.encoder_trials("mock-ffmpeg", "mock-ffprobe", "h264", 128, 128, 30)
            self.assertEqual(result[0][0]["state"], "initialisation-failed")
            self.assertIsNone(render_composition.probe_encoder("mock-ffmpeg", ffprobe="mock-ffprobe"))
        render_composition.encoder_trials.cache_clear()


class PortableProjectTests(unittest.TestCase):
    def test_move_relink_and_preserve_editable_sidecars(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            media = root / "Źródło"
            media.mkdir()
            audio = media / "Żółć.wav"
            audio.write_bytes(b"master")
            image = media / "Żółć.png"
            image.write_bytes(b"art")
            vocal = media / "Back.wav"
            vocal.write_bytes(b"backing")
            lyric_sync.write_json(audio.with_suffix(".words.json"),
                                  [{"text": "écho", "start": .4, "end": 1.0}])
            edit = {"source": "the existing draft signature", "edits": {"1": None, "3": [.54, 1.0]}}
            lyric_sync.write_json(audio.with_suffix(".sync.json"), edit)
            import stem_evidence
            options = {"format": "portrait", "face": True, "outputDir": "/private/root", "automationIntensity": .66}
            project = portable_project.create(root / "Outgoing", {
                "audio": audio, "cover": image, "evidence": {"sources": {"back": {
                    "path": str(vocal), "id": "back", "role": "backing-vocals", "origin": "supplied", "offsetUs": 23_000
                }}},
            }, options)
            moved = root / "Przeniesiony folder"
            project.parent.rename(moved)
            project = moved / project.name
            assets, settings, stems = portable_project.open_track(project)
            self.assertEqual(settings, {"format": "portrait", "face": True, "automationIntensity": .66})
            self.assertEqual(json.loads(Path(assets["master"]).with_suffix(".sync.json").read_bytes()), edit)
            self.assertEqual(stems[0]["offsetUs"], 23_000)
            self.assertEqual(stems[0]["sha256"], stem_evidence.identity(vocal))
            self.assertEqual(stem_evidence.project_rows(stems)[0][4], "supplied")
            Path(assets["cover"]).unlink()
            self.assertEqual(portable_project.inspect(project)[1], [{"asset": "cover", "status": "missing"}])
            with self.assertRaises(ValueError):
                portable_project.relink(project, "cover", audio)
            portable_project.relink(project, "cover", image)
            project_doc, issues = portable_project.inspect(project, verify=True)
            self.assertEqual(issues, [])
            self.assertNotIn(str(root), json.dumps(project_doc))

    def test_relative_reference_cannot_escape_and_external_reference_can_relink(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "Source.wav"
            source.write_bytes(b"audio")
            manifest = portable_project.create(root / "References", {"audio": source}, {}, packed=False)
            relocated = root / "Relocated.wav"
            source.rename(relocated)
            portable_project.relink(manifest, "master", relocated)
            self.assertEqual(portable_project.open_track(manifest)[0]["master"], str(relocated.resolve()))
            data = portable_project.read(manifest)
            data["assets"]["master"].update(external=False, path="../Relocated.wav")
            lyric_sync.write_json(manifest, data)
            with self.assertRaises(ValueError):
                portable_project.read(manifest)

    def test_a_save_says_who_did_it_and_python_takes_over(self):
        with tempfile.TemporaryDirectory() as folder:
            audio = Path(folder) / "Song.wav"
            audio.write_bytes(b"audio")

            def who(name, tool):
                before = implementations.counted().get("Project saving", {})
                with patch.dict("os.environ", {"PROTOKE_DIRECTOR_CLI": tool}):
                    manifest = portable_project.create(Path(folder) / name, {"audio": audio}, {"font": "Georgia"})
                self.assertEqual(portable_project.open_track(manifest)[1], {"font": "Georgia"})
                return [key for key, count in implementations.counted()["Project saving"].items() if count != before.get(key, 0)]

            self.assertEqual(who("missing", ""), ["python"])
            self.assertEqual(who("broken", "/usr/bin/false"), ["python"])
            if tool := os.environ.get("PROTOKE_DIRECTOR_CLI"):
                self.assertEqual(who("native", tool), ["native"])
            self.assertFalse([p for p in Path(folder).iterdir() if p.name.startswith(".")])
            with self.assertRaises(FileExistsError):
                portable_project.create(Path(folder) / "missing", {"audio": audio}, {})


if __name__ == "__main__":
    unittest.main()
