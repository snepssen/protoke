import array
import math
import os
import stat
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import audio_decode  # noqa: E402
import audio_visuals  # noqa: E402
import platform_support  # noqa: E402
import stem_evidence  # noqa: E402

FFMPEG = platform_support.find_ffmpeg()
TOOL = audio_decode.tool()


def write_song(path, rate=44100, seconds=1.5):
    values = array.array("h")
    for index in range(int(rate * seconds)):
        t = index / rate
        values.append(int(9000 * math.sin(2 * math.pi * 220 * t) + 5000 * math.sin(2 * math.pi * 5230 * t)))
        values.append(int(12000 * math.sin(2 * math.pi * 331 * t) * math.exp(-t)))
    with wave.open(str(path), "wb") as target:
        target.setparams((2, 2, rate, 0, "NONE", ""))
        target.writeframes(values.tobytes())


class AudioDecodeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.song = self.folder / "Song.wav"
        write_song(self.song)

    def tool(self, script):
        path = self.folder / "tool"
        path.write_text("#!/bin/sh\n" + script)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": str(path)})

    @unittest.skipUnless(TOOL and FFMPEG and sys.platform == "darwin", "needs the native tool and FFmpeg")
    def test_native_samples_are_ffmpegs_samples(self):
        for rate in (44100, 48000, 24000, 32000):
            write_song(self.song, rate)
            for target, kind in ((16000, "f32"), (24000, "f32"), (400, "f32"), (2000, "f32"), (16000, "s16"), (4000, "voice")):
                with self.subTest(source=rate, target=target, kind=kind):
                    ours = audio_decode.native(self.song, target, kind)
                    with mock.patch.object(audio_decode, "native", return_value=None):
                        theirs = audio_decode.decode(self.song, FFMPEG, target, kind)
                    self.assertEqual(len(ours), len(theirs))
                    self.assertTrue(ours == theirs, "samples differ")

    @unittest.skipUnless(TOOL and FFMPEG and sys.platform == "darwin", "needs the native tool and FFmpeg")
    def test_a_limit_and_the_metadata_match_too(self):
        ours = audio_decode.native(self.song, 400, seconds=1)
        with mock.patch.object(audio_decode, "native", return_value=None):
            self.assertTrue(ours == audio_decode.decode(self.song, FFMPEG, 400, seconds=1))
        found = stem_evidence.probe(self.song, None)
        with mock.patch.object(audio_decode, "info", return_value=None):
            self.assertEqual(found, stem_evidence.probe(self.song, platform_support.find_ffprobe(FFMPEG)))

    @unittest.skipUnless(FFMPEG and os.name == "posix", "needs FFmpeg")
    def test_ffmpeg_takes_over_when_the_tool_refuses(self):
        for script in ("echo '{\"error\": \"no\"}'; exit 1\n", "exit 0\n", "printf abc\n"):
            with self.subTest(script=script), self.tool(script):
                self.assertIsNone(audio_decode.native(self.song, 16000))
                self.assertEqual(len(audio_decode.decode(self.song, FFMPEG, 16000)), 24000 * 4)

    def test_a_file_nobody_can_read_says_so(self):
        with mock.patch.object(audio_decode, "native", return_value=None):
            with self.assertRaisesRegex(audio_decode.DecodeError, "needs FFmpeg"):
                audio_decode.decode(self.song, None, 16000)
            failed = subprocess.CompletedProcess([], 1, b"", b"Invalid data")
            with mock.patch.object(audio_decode.subprocess, "run", return_value=failed):
                with self.assertRaisesRegex(audio_decode.DecodeError, "Invalid data"):
                    audio_decode.decode(self.song, "ffmpeg", 16000)
                with self.assertRaisesRegex(RuntimeError, "for preview: Invalid data"):
                    audio_visuals.decode_wav(self.song, self.folder / "mix.wav", "ffmpeg")

    def test_the_preview_mix_is_a_plain_wav(self):
        with mock.patch.object(audio_decode, "native", return_value=array.array("h", [1, -2, 3]).tobytes()):
            audio_visuals.decode_wav(self.song, self.folder / "mix.wav", None)
        self.assertEqual(list(audio_visuals.read_wav(self.folder / "mix.wav")), [1, -2, 3])


if __name__ == "__main__":
    unittest.main()
