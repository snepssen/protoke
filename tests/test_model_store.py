import os
import stat
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import acoustic_performance  # noqa: E402
import components  # noqa: E402
import ipa_model  # noqa: E402
import model_store  # noqa: E402
import platform_support  # noqa: E402
from separate import uvr  # noqa: E402
import transcribe  # noqa: E402
from transcribe import hub, mlx_parakeet, onnx_parakeet  # noqa: E402

BUNDLED = os.environ.get("PROTOKE_DIRECTOR_CLI")


@unittest.skipUnless(BUNDLED and os.path.isfile(BUNDLED), "needs the app's protoke tool")
class PinTests(unittest.TestCase):
    def test_both_sides_name_the_same_files(self):
        import json
        import subprocess

        listed = {row["id"]: row for row in json.loads(subprocess.check_output([BUNDLED, "models", "list"]))["models"]}
        self.assertEqual(set(listed), {name for names in components.STORED.values() for name in names} | {"voice-separation", "word-sounds"})
        for module, name in ((ipa_model, "ipa"), (acoustic_performance, "music-lyrics")):
            row = listed[name]
            self.assertEqual((row["repository"], row["revision"]), (module.REPOSITORY, module.REVISION))
            self.assertEqual({file["name"]: file["sha256"] for file in row["files"]}, module.FILES)
            self.assertEqual({file["name"]: file["address"] for file in row["files"]},
                             {file: f"https://huggingface.co/{module.REPOSITORY}/resolve/{getattr(module, 'SOURCES', {}).get(file, module.REVISION)}/{file}" for file in module.FILES})
            self.assertTrue(str(module.managed_root()).endswith(os.path.join("models", name, module.REVISION)))
        # The Python separator downloads the same file for itself, without a pin.
        self.assertEqual([file["name"] for file in listed["voice-separation"]["files"]], [uvr.MODELS[uvr.SMOOTH]])
        for repo, (name, sizes) in hub.STORED.items():
            self.assertEqual((listed[name]["repository"], listed[name]["revision"]), (repo, hub.REVISIONS[repo]))
            self.assertEqual({file["name"]: file["size"] for file in listed[name]["files"]}, sizes)
            self.assertEqual({file["address"].split("/")[-2] for file in listed[name]["files"]}, {hub.SOURCES.get(repo, hub.REVISIONS[repo])})

    def test_status_reads_the_folders_python_uses(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(platform_support, "cache_dir", return_value=folder), \
                mock.patch.dict(os.environ, {"HF_HOME": folder}):
            os.environ.pop("HF_HUB_CACHE", None)
            for repo, (name, _) in hub.STORED.items():
                row = model_store.status(name)[name]
                self.assertEqual((row["state"], os.path.realpath(row["folder"])), ("absent", os.path.realpath(hub.folders(repo)[0])))


@unittest.skipUnless(os.name == "posix", "uses a shell script")
class StoreTests(unittest.TestCase):
    """The tool, stood in for by a small script."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.tool = self.root / "protoke"
        for patch in (mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": str(self.tool), "HF_HOME": str(self.root / "hf")}),
                      mock.patch.object(platform_support, "cache_dir", return_value=str(self.root)),
                      mock.patch.dict(components._JOBS, clear=True)):
            patch.start()
            self.addCleanup(patch.stop)
        os.environ.pop("HF_HUB_CACHE", None)

    def script(self, install="exit 1", state="absent", removable=0):
        row = f'{{"id": "\'$name\'", "state": "{state}", "folder": "/f", "removable": {removable}, "partial": 0}}'
        self.tool.write_text(f"""#!/bin/sh
echo "$@" >> '{self.root}/calls'
action=$2; shift 4
if [ $action = install ]; then {install}
fi
rows=""
for name in "$@"; do rows="$rows${{rows:+, }}"'{row}'; done
echo "{{\\"models\\": [$rows]}}"
""")
        self.tool.chmod(self.tool.stat().st_mode | stat.S_IXUSR)

    def calls(self):
        return (self.root / "calls").read_text().splitlines()

    def wait(self, name):
        for _ in range(400):
            if not (state := components.status(name))["running"]:
                return state
            time.sleep(.01)
        self.fail("still running")

    def test_progress_and_the_folder_come_back(self):
        self.script("""echo 'progress:0.5 Halfway' >&2; echo '{"models": [{"folder": "/there"}]}'; exit 0""")
        seen = []
        self.assertEqual(model_store.install("ipa", lambda *step: seen.append(step)), "/there")
        self.assertIn((0.5, "Halfway"), seen)
        self.assertEqual(self.calls(), [f"models install --root {self.root}/models --attached ipa"])

    def test_the_stores_reason_reaches_the_person(self):
        self.script("""echo '{"error": "No room."}'; exit 1""")
        with self.assertRaisesRegex(model_store.StoreFailure, "No room."):
            model_store.install("ipa")

    def test_a_tool_that_hangs_does_not_hold_up_settings(self):
        self.tool.write_text("#!/bin/sh\nexec sleep 30\n")
        self.tool.chmod(0o755)
        with mock.patch.object(model_store, "STATUS_SECONDS", .2):
            self.assertRaises(model_store.StoreFailure, model_store.status, "ipa")
            self.assertEqual(components._stored(("ipa",)), {})

    def test_stopping_ends_the_tool(self):
        self.script(f"echo $$ > '{self.root}/pid'; echo 'progress:0.1 Downloading' >&2; exec sleep 60")
        with mock.patch.object(components, "speech_status", return_value={
                "ready": False, "runtime": True, "modelRepository": mlx_parakeet.DEFAULT_MODEL}):
            components.start(components.SPEECH)
            for _ in range(400):
                if components.status(components.SPEECH)["progress"] is not None:
                    break
                time.sleep(.01)
            with self.assertRaises(ValueError):
                components.remove(components.SPEECH)
            components.stop(components.SPEECH)
            state = self.wait(components.SPEECH)
        self.assertIsNone(state["error"])
        self.assertIn("Stopped", state["note"])
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.root / "pid").read_text()), 0)

    def test_speech_setup_needs_no_python_package(self):
        self.script("""echo '{"models": [{"folder": "/f"}]}'; exit 0""")
        with mock.patch.object(components, "speech_status", return_value={
                "ready": False, "runtime": True, "modelRepository": mlx_parakeet.DEFAULT_MODEL}), \
                mock.patch.object(components, "_python_has", return_value=False), \
                mock.patch.object(components, "apple_silicon", return_value=True), \
                mock.patch.object(components.bootstrap, "run") as run:
            components.setup_speech(lambda line: None)
        run.assert_not_called()
        self.assertTrue(self.calls()[-1].endswith("--attached parakeet-mlx"))

    def test_checking_reports_damage(self):
        with mock.patch.object(components, "apple_silicon", return_value=True), \
                mock.patch.dict(components.STATUS, {components.SPEECH: dict}):
            for state, error in (("ready", None), ("damaged", "damaged"), ("absent", "missing")):
                with self.subTest(state=state):
                    self.script(state=state)
                    components.start(components.SPEECH, "check")
                    done = self.wait(components.SPEECH)
                    self.assertEqual(bool(done["error"]), error is not None)
                    self.assertIn(error or "matches", done["error"] or done["note"])
        self.assertTrue(any("verify" in line and line.endswith(" parakeet-mlx") for line in self.calls()))

    def test_only_components_with_own_files_can_be_removed(self):
        self.script(removable=7)
        with mock.patch.dict(components.STATUS, {components.ACOUSTIC: dict}):
            self.assertEqual(components.remove(components.ACOUSTIC)["removable"], 14)
        self.assertIn(f"models remove --root {self.root}/models ipa music-lyrics", self.calls())
        for name in (components.SEPARATION, "everything"):
            with self.assertRaises(ValueError):
                components.remove(name)

    def test_a_damaged_model_is_replaced(self):
        self.script(state="damaged")
        with mock.patch.object(components.programs, "locate", return_value="/bin/espeak-ng"), \
                mock.patch.object(ipa_model, "discover", return_value=("m", "v")), \
                mock.patch.object(ipa_model, "status", return_value={"runtime": True, "installed": True, "revision": "r"}), \
                mock.patch.object(acoustic_performance, "discover", return_value="folder"), \
                mock.patch.object(ipa_model, "install") as phonemes, \
                mock.patch.object(acoustic_performance, "install") as music:
            self.assertFalse(components.acoustic_status()["model"])
            components.setup_acoustic(lambda line: None)
        phonemes.assert_called_once()
        music.assert_called_once()

    def test_preparing_a_song_never_downloads(self):
        self.script()
        for engine, version in ((mlx_parakeet.MlxParakeetEngine, "mlx_version"), (onnx_parakeet.OnnxParakeetEngine, "available")):
            with self.subTest(engine=engine.name), mock.patch.object(mlx_parakeet.native, version, return_value="1"), \
                    mock.patch.object(mlx_parakeet.sys, "platform", "darwin"), \
                    mock.patch.object(mlx_parakeet.platform, "machine", return_value="arm64"):
                self.assertEqual(engine.availability(), (False, hub.NOT_INSTALLED))
                with self.assertRaisesRegex(transcribe.EngineUnavailable, r"not available\. .*Settings\.$"):
                    transcribe.create(engine.name, ffmpeg="ffmpeg")
        with self.assertRaisesRegex(transcribe.EngineFailed, "Settings"):
            hub.fetch(mlx_parakeet.DEFAULT_MODEL)
        with mock.patch.object(transcribe, "available", return_value=[]), \
                mock.patch.object(mlx_parakeet.MlxParakeetEngine, "availability", return_value=(False, hub.NOT_INSTALLED)), \
                self.assertRaisesRegex(transcribe.EngineUnavailable, "Set up speech recognition"):
            transcribe.resolve()
        self.assertFalse(any("install" in call for call in self.calls()))

    def test_recognition_uses_the_copy_the_store_trusts(self):
        self.script(state="ready")
        with mock.patch.object(mlx_parakeet, "_complete", return_value=True):
            self.assertEqual(hub.installed(mlx_parakeet.DEFAULT_MODEL, mlx_parakeet._complete), "/f")
            self.script(state="damaged")
            self.assertIsNone(hub.installed(mlx_parakeet.DEFAULT_MODEL, mlx_parakeet._complete))

    def test_the_second_recogniser_is_a_choice_of_its_own(self):
        self.script("""echo '{"models": [{"folder": "/f"}]}'; exit 0""")
        with mock.patch.object(components, "apple_silicon", return_value=True), \
                mock.patch.object(components.native, "runtime_version", return_value="1"):
            self.assertIn(components.BACKUP, components.offered())
            components.start(components.BACKUP)
            self.assertIsNone(self.wait(components.BACKUP)["error"])
        self.assertTrue(any(call.endswith("--attached parakeet-onnx") for call in self.calls()))
        with mock.patch.object(components, "apple_silicon", return_value=False):
            self.assertNotIn(components.BACKUP, components.offered())
            self.assertEqual(components._models(components.SPEECH), ("parakeet-onnx",))

    def test_the_tool_is_told_the_same_shared_cache(self):
        self.tool.write_text("""#!/bin/sh
echo "{\\"models\\": [{\\"id\\": \\"ipa\\", \\"cache\\": \\"$HF_HUB_CACHE\\"}]}"
""")
        self.tool.chmod(0o755)
        self.assertEqual(model_store.status("ipa")["ipa"]["cache"], str(self.root / "hf" / "hub"))


class SharedCacheTests(unittest.TestCase):
    def test_the_rules_are_those_of_the_hub_library(self):
        home = os.path.expanduser("~")
        for environment, expected in (({}, f"{home}/.cache/huggingface/hub"),
                                      ({"XDG_CACHE_HOME": "/x"}, "/x/huggingface/hub"),
                                      ({"XDG_CACHE_HOME": "/x", "HF_HOME": "~/hf"}, f"{home}/hf/hub"),
                                      ({"HF_HOME": "/h", "HUGGINGFACE_HUB_CACHE": "/old"}, "/old"),
                                      ({"HUGGINGFACE_HUB_CACHE": "/old", "HF_HUB_CACHE": "/new"}, "/new")):
            with self.subTest(environment), mock.patch.dict(os.environ, environment):
                for name in {"XDG_CACHE_HOME", "HF_HOME", "HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE"} - set(environment):
                    os.environ.pop(name, None)
                self.assertEqual(os.path.normpath(platform_support.hub_cache()), os.path.normpath(expected))
                self.assertTrue(str(ipa_model.folders()[-1]).startswith(os.path.normpath(platform_support.hub_cache())))


class FolderTests(unittest.TestCase):
    def test_own_copy_first_and_only_at_the_pinned_size(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(platform_support, "cache_dir", return_value=root), \
                mock.patch.dict(os.environ, {"HF_HOME": root}), \
                mock.patch.dict(hub.STORED, {mlx_parakeet.DEFAULT_MODEL: ("parakeet-mlx", {"config.json": 1, "model.safetensors": 2})}):
            for name in ("HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE", "PROTOKE_DIRECTOR_CLI"):
                os.environ.pop(name, None)
            own, shared = map(Path, hub.folders(mlx_parakeet.DEFAULT_MODEL))
            self.assertTrue(mlx_parakeet.MlxParakeetEngine.needs_download())
            for folder in (shared, own):
                folder.mkdir(parents=True)
                (folder / "config.json").write_text("x")
                (folder / "model.safetensors").write_text("x")
                self.assertNotEqual(hub.installed(mlx_parakeet.DEFAULT_MODEL, mlx_parakeet._complete), str(folder))
                (folder / "model.safetensors").write_text("xy")
                self.assertEqual(hub.installed(mlx_parakeet.DEFAULT_MODEL, mlx_parakeet._complete), str(folder))
            self.assertFalse(mlx_parakeet.MlxParakeetEngine.needs_download())
            self.assertTrue(onnx_parakeet.OnnxParakeetEngine.needs_download())


if __name__ == "__main__":
    unittest.main()
