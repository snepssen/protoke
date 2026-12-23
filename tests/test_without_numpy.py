"""NumPy is optional in the browser studio. Without it the artwork stays still."""
import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import app  # noqa: E402


class WithoutNumPyTests(unittest.TestCase):
    def test_artwork_stays_still(self):
        job, cover = {"log": []}, str(ROOT / "docs/img/studio-media.png")
        prepared = {"folder": "somewhere", "audio": "song.wav", "cover": cover}
        settings = {"compositionMode": "artwork", "director": False, "format": "landscape"}
        with mock.patch.object(app.artwork, "analyse", side_effect=ModuleNotFoundError("No module named 'numpy'")), \
                mock.patch.object(app.artwork, "_probe", return_value=(64, 64)):
            direction = app.direction_for(job, prepared, settings)
        self.assertEqual(direction["artwork"]["protection"], {"plate": cover, "mode": "static"})
        self.assertIn("Moving it needs NumPy.", "".join(map(str, job["log"])))


if __name__ == "__main__":
    unittest.main()
