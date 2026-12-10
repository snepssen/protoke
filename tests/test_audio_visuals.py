import array
import math
from pathlib import Path
import tempfile
import unittest

import audio_visuals as av


class EqualiserTests(unittest.TestCase):
    def test_quieter_high_notes_have_their_own_band_and_silence_settles(self):
        samples = array.array("h", (
            round(12000 * math.sin(math.tau * 100 * i / av.RATE)
                  + 1200 * math.sin(math.tau * 4000 * i / av.RATE))
            if av.RATE < i < av.RATE * 2 else 0
            for i in range(av.RATE * 3)
        ))
        frames = av._normalised_bands(samples)
        note = frames[av.BAND_FPS + av.BAND_FPS // 2]
        self.assertGreater(max(note[:4]), 75)
        self.assertGreater(max(note[-5:]), 75)
        self.assertEqual(max(frames[0]), 0)
        self.assertLess(max(frames[-1]), 3)

    def test_palette_roles_distinguish_peaks_quiet_bass_vocal_and_melody(self):
        bass = 0
        mid = min(range(av.BAND_COUNT), key=lambda i: abs(1000 - av.BAND_FREQUENCIES[i]))
        high = av.BAND_COUNT - 1
        self.assertEqual(av._band_role(bass, 97, None), av.PEAK)
        self.assertEqual(av._band_role(high, 16, None), av.QUIET)
        self.assertEqual(av._band_role(bass, 65, None), av.BASS)
        self.assertEqual(av._band_role(mid, 67, None), av.VOICE)
        self.assertEqual(av._band_role(mid, 67, 0), av.MELODY)
        mix = [[10000] * av.BAND_COUNT]
        vocal = [[0] * av.BAND_COUNT]
        vocal[0][mid] = 9000
        mask = av._vocal_bands(mix, vocal)[0]
        self.assertEqual(av._band_role(mid, 67, mask), av.VOICE)
        self.assertEqual(av._band_role(high, 67, mask), av.MELODY)
        self.assertEqual(av.equaliser_palette({"accent": "#e31a52"})[av.PEAK], "#E31A52")

    def test_outward_pulse_only_launches_between_lyric_phrases(self):
        beats = [1.0, 1.5, 2.0, 2.5]
        lyrics = av.lyric_windows([{"start": 1.84, "end": 2.3}])
        starts = [item[0] for item in lyrics]
        near, level = av._outward_pulse(beats, 0, 1.10, .8, lyrics, starts)
        far, _ = av._outward_pulse(beats, 0, 1.40, .8, lyrics, starts)
        self.assertGreater(level, .5)
        self.assertLess(near, far)
        self.assertEqual(av._outward_pulse(beats, 2, 2.1, .8, lyrics, starts)[1], 0)
        self.assertEqual(av._outward_pulse(beats, 1, 1.85, .8, lyrics, starts)[1], 0)

    def test_visuals_are_mirrored_and_party_strands_follow_song_activity(self):
        data = av.Analysis(0.1, [], [[100] + [0] * 21] * 2,
                           [(0.0, 0.0)] * 4 + [(0.05, 0.8)] * 4, [])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bars.ass"
            av.write_equaliser(path, data, {"width": 640, "height": 360},
                               {"waveform": "center", "visualMode": "party", "extremeMode": True})
            events = [line for line in path.read_text().splitlines() if line.startswith("Dialogue:")]
        first = next(event for event in events if event.startswith("Dialogue: 1,0:00:00.00,"))
        self.assertEqual(first.count("m "), 2)
        strands = [event for event in events if event.startswith("Dialogue: 0,")]
        self.assertEqual(len(strands), 3)
        self.assertTrue(all(",0:00:00.05," in event for event in strands))
