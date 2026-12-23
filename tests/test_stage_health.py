import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import acoustic_performance  # noqa: E402
import acoustic_pilot  # noqa: E402
import ipa_model  # noqa: E402
import performance_timing  # noqa: E402
import stage_health as health  # noqa: E402

WORDS = [{"text": "sing", "start": 1.0, "end": 1.4}]


class StageHealthTests(unittest.TestCase):
    """A prepared song says which analysis stages ran, and why the others did not."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.audio = self.folder / "Song.wav"
        self.audio.write_bytes(b"audio")
        self.stages = health.Stages()
        environment = mock.patch.dict(os.environ, {"XDG_CACHE_HOME": str(self.folder), "PROTOKE_PHONETIC_CLI": ""})
        environment.start()
        self.addCleanup(environment.stop)
        for target in (acoustic_performance.platform_support, performance_timing.platform_support):
            patch = mock.patch.object(target, "cache_dir", return_value=str(self.folder / "cache"))
            patch.start()
            self.addCleanup(patch.stop)

    def tool(self, version="1.24.2", found=True, code=0):
        """A stand-in for protokealign that answers `runtime` and writes a small timeline."""
        path = self.folder / f"tool-{version}-{code}"
        answer = json.dumps({"found": found, "qualified": "1.24.2", **({"version": version} if version else {})})
        timeline = json.dumps({"words": WORDS, "events": [{"unlabelled": [{"start": 2, "end": 3}]}]})
        path.write_text(f"""#!/bin/sh
if [ "$1" = runtime ]; then echo '{answer}'; exit 0; fi
while [ $# -gt 1 ]; do if [ "$1" = --output ]; then echo '{timeline}' > "$2"; fi; shift; done
exit {code}
""")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        os.environ["PROTOKE_PHONETIC_CLI"] = str(path)
        return path

    def model(self, content=b"weights"):
        folder = self.folder / "model"
        folder.mkdir(exist_ok=True)
        (folder / "model.onnx").write_bytes(content)
        return [mock.patch.object(acoustic_performance, "FILES", {"model.onnx": __import__("hashlib").sha256(b"weights").hexdigest()}),
                mock.patch.object(acoustic_performance, "folders", return_value=[folder])]

    def music(self):
        value = acoustic_performance.analyse(str(self.audio), None, WORDS, "", health=self.stages.reporter("music"))
        return value, self.stages.records["music"]

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_the_music_pass_names_each_reason_it_could_not_run(self):
        with mock.patch.object(acoustic_performance, "folders", return_value=[self.folder / "none"]):
            self.assertEqual(self.music()[1]["status"], health.RUNTIME_ABSENT)
            self.tool(version=None, found=False)
            self.assertEqual(self.music()[1]["status"], health.RUNTIME_ABSENT)
            os.environ["PROTOKE_PHONETIC_CLI"] = ""
            self.tool(version=None, found=True, code=3)
            self.assertEqual(self.music()[1]["status"], health.RUNTIME_INCOMPATIBLE)
            self.tool()
            value, record = self.music()
            self.assertEqual((value, record["status"]), ((None, None), health.MODEL_ABSENT))
            self.assertIn("recogniser's own timing", record["detail"])
        for patch in self.model(b"other weights"):
            patch.start()
            self.addCleanup(patch.stop)
        self.assertEqual(self.music()[1]["status"], health.MODEL_INCOMPATIBLE)

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_the_music_pass_reports_success_reuse_failure_and_its_runtime(self):
        for patch in self.model():
            patch.start()
            self.addCleanup(patch.stop)
        self.tool(code=1)
        self.assertEqual(self.music()[1]["status"], health.FAILED)
        self.tool()
        (timeline, path), record = self.music()
        self.assertEqual((record["status"], record["runtime"], record["words"], record["eventsWithoutWords"]),
                         (health.SUCCEEDED, "1.24.2", 1, 1))
        self.assertEqual(self.music()[1]["status"], health.REUSED)
        self.assertEqual(health.incomplete(self.stages.rows()), [])
        with mock.patch.object(ipa_model, "runtime_report", return_value={"found": True, "version": "1.25.0"}):
            (_, other), record = self.music()
        self.assertEqual((record["status"], record["runtime"]), (health.SUCCEEDED, "1.25.0"))
        self.assertNotEqual(other, path, "another runtime keeps its own result")

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_removing_a_model_keeps_what_it_found(self):
        for patch in self.model():
            patch.start()
            self.addCleanup(patch.stop)
        self.tool()
        (timeline, _), _ = self.music()
        with mock.patch.object(acoustic_performance, "folders", return_value=[self.folder / "none"]):
            (kept, _), record = self.music()
            self.assertEqual((kept, record["status"]), (timeline, health.REUSED))
            self.audio.write_bytes(b"other audio")
            self.assertEqual(self.music()[1]["status"], health.MODEL_ABSENT)

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_removing_the_phoneme_model_keeps_the_sounds_it_found(self):
        report = {"schema": "x"}
        ready = mock.patch.object(ipa_model, "capability", return_value=(health.READY, "1.24.2"))
        absent = mock.patch.object(ipa_model, "capability", return_value=(health.MODEL_ABSENT, "1.24.2"))
        script = self.tool()
        script.write_text(script.read_text().replace(json.dumps({"words": WORDS, "events": [{"unlabelled": [{"start": 2, "end": 3}]}]}), json.dumps(report)))
        used = []

        def project(found, *_):
            used.append(found)
            return [[dict(word) for word in WORDS]], {}

        with mock.patch.object(performance_timing, "project", side_effect=project), \
                mock.patch.object(ipa_model, "discover", return_value=("model", "vocabulary")), \
                mock.patch.object(performance_timing.shutil, "which", return_value="espeak-ng"):
            with ready:
                self.assertEqual(self.phonemes()[1]["status"], health.SUCCEEDED)
            with absent:
                self.assertEqual(self.phonemes()[1]["status"], health.REUSED)          # the song's own file
                self.audio.with_suffix(".performance.json").unlink()
                self.assertEqual(self.phonemes()[1]["status"], health.REUSED)          # the shared cache
                self.assertEqual(used, [report, report])
                for cached in (self.folder / "cache" / "recognition").glob("*.phonetics.json"):
                    cached.unlink()
                self.assertEqual(self.phonemes()[1]["status"], health.REUSED)          # another runtime, or no cache
                self.assertEqual(used, [report, report])
                self.assertEqual(self.phonemes("sing it")[1]["status"], health.MODEL_ABSENT)

    def phonemes(self, lyrics="sing"):
        return performance_timing.recognise(str(self.audio), None, WORDS, lyrics, WORDS, 3., lambda s: None, lambda m: None,
                                            health=self.stages.reporter("phonemes"))[0], self.stages.records["phonemes"]

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_the_phoneme_pass_reports_each_outcome(self):
        self.assertEqual(self.phonemes("")[1]["status"], health.NOT_NEEDED)
        for state in (health.RUNTIME_ABSENT, health.MODEL_ABSENT, health.MODEL_INCOMPATIBLE):
            self.audio.with_suffix(".performance.json").unlink(missing_ok=True)
            with mock.patch.object(ipa_model, "capability", return_value=(state, None)):
                value, record = self.phonemes()
            self.assertEqual((record["status"], value["phonemes"]), (state, state))
            self.assertTrue(record["detail"])
            self.assertEqual(len(value["lines"]), 1, "word timing does not depend on this stage")
        with mock.patch.object(ipa_model, "capability", return_value=(health.MODEL_ABSENT, None)):
            self.assertEqual(self.phonemes()[1]["status"], health.KEPT, "saved timing is not claimed as an analysis")
        self.audio.with_suffix(".performance.json").unlink()
        self.tool(code=1)
        with mock.patch.object(ipa_model, "capability", return_value=(health.READY, "1.24.2")), \
             mock.patch.object(ipa_model, "discover", return_value=("model", "vocabulary")), \
             mock.patch.object(performance_timing.shutil, "which", return_value="espeak-ng"):
            self.assertEqual(self.phonemes()[1]["status"], health.FAILED)

    def test_the_pilot_separates_missing_parts_from_a_broken_qualification(self):
        helper = self.folder / "helper"
        helper.write_text("")
        os.environ["PROTOKE_E24_MODELS"] = str(self.folder)
        with mock.patch.object(acoustic_pilot.shutil, "which", return_value=str(helper)):
            self.assertEqual(acoustic_pilot._asset_state(None)[1], health.RUNTIME_ABSENT)
            self.assertEqual(acoustic_pilot._asset_state(helper)[1], health.MODEL_ABSENT)
            models = self.folder / "acoustic-pilot-e24"
            models.mkdir()
            for name in ("e9-e10.json", "ownership.json"):
                (models / name).write_text("{}")
            self.assertEqual(acoustic_pilot._asset_state(helper)[1], health.QUALIFICATION)

    def test_a_missing_stage_is_never_summarised_as_complete(self):
        self.stages.report("recognition", health.SUCCEEDED)
        self.stages.report("pilot", health.DISABLED)
        self.assertEqual(health.incomplete(self.stages.rows()), [])
        for status in set(health.STATUSES) - set(health.EXPECTED):
            self.stages.report("music", status)
            self.assertIn("without: music-aware", health.summary(self.stages.rows()))
        with self.assertRaises(ValueError):
            self.stages.report("music", "fine")
        with self.assertRaises(TypeError):
            self.stages.report("recognition", health.SUCCEEDED, runtime={"mlx": "0.32.5"})


if __name__ == "__main__":
    unittest.main()
