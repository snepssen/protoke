"""The libraries of a Windows file are read from the file itself, on any system."""
import struct
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import windows_libass  # noqa: E402


def library(ordinary, delayed):
    """A minimal 64-bit file with one section at address 0x1000 that holds both import tables."""
    text, body = b"", bytearray(20 * (len(ordinary) + 1) + 32 * (len(delayed) + 1))
    second = 20 * (len(ordinary) + 1)
    for i, name in enumerate(ordinary + delayed):
        at = 0x1000 + len(body) + len(text)
        struct.pack_into("<I", body, 20 * i + 12 if i < len(ordinary) else second + 32 * (i - len(ordinary)) + 4, at)
        text += name.encode() + b"\0"
    body = bytes(body) + text
    optional = bytearray(240)
    struct.pack_into("<H", optional, 0, 0x20B)
    struct.pack_into("<I", optional, 112 + 8, 0x1000)
    struct.pack_into("<I", optional, 112 + 8 * 13, 0x1000 + second)
    head = b"MZ".ljust(0x3C, b"\0") + struct.pack("<I", 64) + b"PE\0\0" + struct.pack("<HHIIIHH", 0x8664, 1, 0, 0, 0, 240, 0) + optional
    head += b".rdata\0\0" + struct.pack("<4I", len(body), 0x1000, len(body), 512) + bytes(16)
    return head.ljust(512, b"\0") + body


class WindowsLibraries(unittest.TestCase):
    def test_ordinary_and_delayed_imports_are_listed(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "a.dll"
            path.write_bytes(library(["libfreetype-6.dll", "KERNEL32.dll"], ["DWrite.dll"]))
            self.assertEqual(windows_libass.imports(path), ["libfreetype-6.dll", "KERNEL32.dll", "DWrite.dll"])
            path.write_bytes(library(["one.dll"], []))
            self.assertEqual(windows_libass.imports(path), ["one.dll"])
            path.write_bytes(b"not a library" * 20)
            with self.assertRaises(ValueError):
                windows_libass.imports(path)

    def test_a_copyleft_part_is_named_with_its_source(self):
        record = "%NAME%\nmingw-w64-ucrt-x86_64-gettext-runtime\n\n%VERSION%\n0.26-2\n\n%BASE%\nmingw-w64-gettext\n\n%LICENSE%\nspdx:LGPL-2.1-or-later\n\n"
        parts = {"gettext-runtime": windows_libass.described(record), "zlib": {"base": "mingw-w64-zlib", "version": "1.3-1", "licence": "Zlib"}}
        self.assertEqual(parts["gettext-runtime"]["licence"], "LGPL-2.1-or-later")
        self.assertEqual(windows_libass.source_names(parts), ["mingw-w64-gettext-0.26-2.src.tar.zst"])

    def test_an_unnamed_licence_must_have_been_read(self):
        record = "%NAME%\nmingw-w64-ucrt-x86_64-{0}\n\n%VERSION%\n1-1\n\n%BASE%\nmingw-w64-{0}\n\n%LICENSE%\ncustom\n"
        self.assertEqual(windows_libass.described(record.format("bzip2"))["licence"], "bzip2-1.0.6")
        # Without a name the build stops at a part it copies. Others it never looks at.
        self.assertEqual(windows_libass.described(record.format("something-new"))["licence"], "")


if __name__ == "__main__":
    unittest.main()
