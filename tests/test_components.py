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
