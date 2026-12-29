import re
import unittest
from pathlib import Path

MACOS = Path(__file__).resolve().parent.parent / 'macos'


class MacOnlyPilotTests(unittest.TestCase):
    """The pilot is qualified on the Mac alone. A file of it that Package.swift
    does not name breaks the Linux and Windows builds, and nothing on a Mac shows it."""

    def test_every_pilot_file_is_left_out_elsewhere(self):
        listed = re.search(r'let pilot = \[(.*?)\]\.map', (MACOS / 'Package.swift').read_text(encoding='utf-8'), re.S)
        named = {f'Pilot{name}.swift' for name in re.findall(r'"(\w+)"', listed[1])}
        self.assertEqual(named, {path.name for path in (MACOS / 'Sources/ProtokeAcoustics').glob('Pilot*.swift')})


if __name__ == '__main__':
    unittest.main()
