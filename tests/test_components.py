import os
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import components  # noqa: E402


class ComponentSetupTests(unittest.TestCase):
    def test_present_parts_are_not_downloaded_again(self):
        lines = []
        with mock.patch.object(components, "speech_status", return_value={
                "runtime": True, "modelRepository": "repo"}), \
                mock.patch.object(components, "_snapshot_ready", return_value=True), \
                mock.patch.object(components.bootstrap, "run") as run, \
                mock.patch.object(components, "_download_speech") as download:
            components.setup_speech(lines.append)
        run.assert_not_called()
        download.assert_not_called()

        with mock.patch.object(components.programs, "locate", return_value="/bin/espeak-ng"), \
                mock.patch.object(components.ipa_model, "discover", return_value=("m", "v")), \
                mock.patch.object(components.ipa_model, "status", return_value={"runtime": True}), \
                mock.patch.object(components.ipa_model, "install") as install:
            components.setup_acoustic(lines.append)
        install.assert_not_called()
        self.assertIn("Phoneme model already downloaded", lines)

    def test_the_bundled_recogniser_needs_no_packages(self):
        for apple, tool in ((True, "mlx_version"), (False, "runtime_version")):
            for bundled in (True, False):
                with self.subTest(apple=apple, bundled=bundled), \
                        mock.patch.object(components, "apple_silicon", return_value=apple), \
                        mock.patch.object(components.native, tool, return_value=bundled), \
                        mock.patch.object(components, "_snapshot_ready", return_value=True), \
                        mock.patch.object(components, "_python_has", return_value=False), \
                        mock.patch.object(components.bootstrap, "engine_steps", return_value=[["pip"]]), \
                        mock.patch.object(components.bootstrap, "run", return_value=None) as run:
                    self.assertEqual(components.speech_status()["ready"], bundled)
                    components.setup_speech(lambda line: None)
                    self.assertEqual(run.called, not bundled)

    def test_a_missing_model_still_gets_its_downloader(self):
        for hub_package in (True, False):
            with self.subTest(hub_package=hub_package), \
                    mock.patch.object(components, "speech_status", return_value={"runtime": True, "modelRepository": "repo"}), \
                    mock.patch.object(components, "_snapshot_ready", return_value=False), \
                    mock.patch.object(components.model_store, "available", return_value=False), \
                    mock.patch.object(components, "_python_has", return_value=hub_package), \
                    mock.patch.object(components.bootstrap, "engine_steps", return_value=[["pip"]]), \
                    mock.patch.object(components.bootstrap, "run", return_value=None) as run, \
                    mock.patch.object(components, "_download_speech") as download:
                components.setup_speech(lambda line: None)
                self.assertEqual(run.called, not hub_package)
                download.assert_called_once()

    def test_a_build_with_only_the_music_runtime_is_usable(self):
        phoneme = {"installed": True, "runtime": False, "revision": "r"}
        for music in (True, False):
            with self.subTest(music=music), \
                    mock.patch.object(components.programs, "locate", return_value="/bin/espeak-ng"), \
                    mock.patch.object(components.ipa_model, "discover", return_value=("m", "v")), \
                    mock.patch.object(components.ipa_model, "status", return_value=phoneme), \
                    mock.patch.object(components.acoustic_performance, "discover", return_value="folder"), \
                    mock.patch.object(components.acoustic_performance, "runtime", return_value=music):
                state = components.acoustic_status()
                self.assertFalse(state["ready"])
                if music:
                    components.setup_acoustic(lambda line: None)
                else:
                    with self.assertRaisesRegex(RuntimeError, "no native acoustic analyser"):
                        components.setup_acoustic(lambda line: None)

    def test_root_package_manager_is_never_run(self):
        with mock.patch.object(components.programs, "locate", return_value=None), \
                mock.patch.object(components.programs, "current_manager", return_value="apt"), \
                mock.patch.object(components.bootstrap, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "sudo apt-get install -y espeak-ng"):
                components.setup_acoustic(lambda line: None)
        run.assert_not_called()

    def test_unknown_component_is_refused(self):
        with self.assertRaises(ValueError):
            components.start("everything")


if __name__ == "__main__":
    unittest.main()
