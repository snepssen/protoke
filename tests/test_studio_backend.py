import hashlib
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]

import implementations  # noqa: E402
import pilot_release  # noqa: E402
try:
    import release  # noqa: E402
except ImportError:                 # tomllib came with Python 3.11
    release = None


def program(code=b"code" * 40, signature=b"S" * 64, linkedit=4096):
    """A small signed Mach-O file: __TEXT-like code, __LINKEDIT and a signature."""
    segment = struct.pack("<II16sQQQQ", 0x19, 72, b"__LINKEDIT", 0, linkedit, 0, len(signature)) + bytes(72 - 56)
    head = 32 + 72 + 16
    sign = struct.pack("<IIII", 0x1D, 16, head + len(code), len(signature))
    return struct.pack("<IIIIIIII", 0xFEEDFACF, 0, 0, 2, 2, 88, 0, 0) + segment + sign + code + signature


class CatalogueTests(unittest.TestCase):
    def test_the_native_catalogue_is_what_the_python_modules_say(self):
        done = subprocess.run([sys.executable, ROOT / "scripts/studio_catalogue.py", "--check"], capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)


class ImplementationTests(unittest.TestCase):
    def setUp(self):
        for name, value in (("_COUNTS", {}), ("_LISTENER", None)):
            patch = mock.patch.object(implementations, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def test_a_fallback_counts_as_python(self):
        self.assertEqual(implementations.choose("Voice measurement", "answer"), "answer")
        self.assertIsNone(implementations.choose("Voice measurement", None))
        self.assertEqual(implementations.counted(), {"Voice measurement": {"native": 1, "python": 1}})

    def test_the_preparation_worker_tells_the_service(self):
        heard = []
        implementations.listen(lambda *row: heard.append(row))
        implementations.used("Rendering", "ffmpeg")
        self.assertEqual(heard, [("Rendering", "ffmpeg")])


class PilotReleaseTests(unittest.TestCase):
    def digest(self, data):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "helper"
            path.write_bytes(data)
            return pilot_release.program_digest(path)

    def test_signing_does_not_change_the_program(self):
        self.assertEqual(self.digest(program()), self.digest(program(signature=b"T" * 900, linkedit=8192)))

    def test_any_other_byte_does(self):
        self.assertNotEqual(self.digest(program()), self.digest(program(code=b"code" * 39 + b"cods")))
        changed = bytearray(program())
        changed[12] = 6                                     # the file type, in the header
        self.assertNotEqual(self.digest(program()), self.digest(bytes(changed)))

    def test_bytes_behind_the_signature_are_refused(self):
        with self.assertRaises(ValueError):
            self.digest(program() + b"more")

    def test_another_program_is_not_qualified(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Protoke.app"
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/MacOS/protokepilot").write_bytes(program(code=b"else" * 40))
            (Path(folder) / "qualified").write_bytes(program(code=b"else" * 40))      # its own copy proves nothing
            with mock.patch.object(pilot_release.subprocess, "run"), self.assertRaisesRegex(ValueError, "not the qualified program"):
                pilot_release.qualify(app, Path(folder) / "qualified", Path(folder) / "work", Path(folder) / "models")
            self.assertFalse((Path(folder) / "work").exists())


@unittest.skipIf(release is None, "Releases are built with Python 3.11 or later")
class ReleaseTests(unittest.TestCase):
    def contents(self, folder, *files):
        for name in (*(f"MacOS/{tool}" for tool in release.MAC_TOOLS), *files):
            path = Path(folder) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
            path.chmod(0o755)
        return Path(folder)

    def test_a_missing_inference_library_stops_the_release(self):
        with tempfile.TemporaryDirectory() as folder:
            with self.assertRaisesRegex(ValueError, "Helpers/espeak-ng.*PROTOKE_MEDIA_TOOLS"):
                release.require_runtime(self.contents(folder, "Frameworks/libonnxruntime.dylib"), "macos-x64")
            contents = self.contents(folder, *release.MEDIA_TOOLS)
            with self.assertRaisesRegex(ValueError, "PROTOKE_MLX_SWIFT"):
                release.require_runtime(contents, "macos-arm64")
            with mock.patch.object(release, "run", return_value='{"found": true, "version": "1.24.2"}'):
                release.require_runtime(contents, "macos-x64")
            with mock.patch.object(release, "run", return_value='{"found": true, "version": null}'), self.assertRaises(ValueError):
                release.require_runtime(contents, "macos-x64")

    def test_the_bundled_library_is_asked_not_the_one_it_was_built_from(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(release.os.environ, PROTOKE_ONNX_LIBRARY="/elsewhere"), \
                mock.patch.object(release, "run", return_value='{"version": "1.24.2"}') as asked:
            release.require_runtime(self.contents(folder, "Frameworks/libonnxruntime.dylib", *release.MEDIA_TOOLS), "macos-x64")
        for call in asked.call_args_list:
            self.assertNotIn("PROTOKE_ONNX_LIBRARY", call.kwargs["env"])

    def test_a_program_that_needs_a_later_macos_stops_the_release(self):
        with tempfile.TemporaryDirectory() as folder:
            contents = self.contents(folder, "Helpers/ffmpeg")
            for asked, late in (("14.0", False), ("13.3", False), ("26.0", True)):
                def answer(program, *_, **__):
                    return "14.0" if program == "plutil" else f"      cmd LC_BUILD_VERSION\n  cmdsize 32\n platform 1\n    minos {asked}\n      sdk 27.0\n"
                with mock.patch.object(release, "run", side_effect=answer):
                    if late:
                        with self.assertRaisesRegex(ValueError, "ffmpeg \\(26.0\\)"):
                            release.require_system(contents)
                    else:
                        release.require_system(contents)

    def test_a_release_offers_the_source_of_its_gpl_programs(self):
        with tempfile.TemporaryDirectory() as folder:
            with self.assertRaisesRegex(ValueError, "media_tools.py sources"):
                release.assemble(Path(folder), Path(folder) / "out", "v" + release.version(), Path(folder) / release.MEDIA_SOURCE.format(release.version()))
            source = Path(folder) / release.MEDIA_SOURCE.format(release.version())
            source.touch()
            with self.assertRaisesRegex(ValueError, "LGPL"):
                release.assemble(Path(folder), Path(folder) / "out", "v" + release.version(), source)
            self.assertFalse((Path(folder) / "out").exists())

    def test_any_other_helper_is_not_released_as_qualified(self):
        with tempfile.TemporaryDirectory() as folder:
            app, given = Path(folder) / "Protoke.app", Path(folder) / "given"
            self.contents(app / "Contents", "MacOS/protokepilot")
            given.touch()
            for signature in ("ad-hoc", "developer-id"):
                with mock.patch.dict(release.os.environ, PROTOKE_QUALIFIED_PILOT=str(given)), self.assertRaises(ValueError):
                    release.acoustic_pilot(app, signature)

    def test_an_archive_must_hold_the_helper_that_was_qualified(self):
        root = "Protoke/Protoke.app/Contents/"
        entries = {root + "Frameworks/libonnxruntime.dylib", root + "MacOS/protokepilot", *(root + name for name in release.MEDIA_TOOLS)}
        archive = mock.Mock(read=lambda name: b"helper")
        good = hashlib.sha256(b"helper").hexdigest()
        release.verify_mac(archive, entries, {"acousticPilot": {"status": "qualified", "helperSHA256": good}}, "macos-x64")
        for record in ({}, {"acousticPilot": {"status": "not included"}}, {"acousticPilot": {"status": "qualified", "helperSHA256": "0" * 64}}):
            with self.assertRaises(ValueError):
                release.verify_mac(archive, entries, record, "macos-x64")
        release.verify_mac(archive, entries - {root + "MacOS/protokepilot"}, {"acousticPilot": {"status": "not included"}}, "macos-x64")


if __name__ == "__main__":
    unittest.main()
