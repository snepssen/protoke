"""Portable musical fixtures. Media here is generated, never checked in."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import wave

import platform_support
import render_composition
import stem_evidence
import visual_automation

FFMPEG = platform_support.find_ffmpeg()


def write_wav(path, rate, samples):
    import numpy as np
    with wave.open(str(path), "wb") as stream:
        stream.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        stream.writeframes(np.rint(samples * 32767).astype("<i2").tobytes())


def fixture(folder):
    import numpy as np
    rate = 24_000
    t = np.arange(rate * 5) / rate
    rng = np.random.default_rng(42)
    drums = np.zeros_like(t)
    for start in (.5, 1, 1.5, 2):
        hit = (t >= start) & (t < start + .12)
        drums[hit] = rng.normal(0, .25, hit.sum()) * np.exp(-48 * (t[hit] - start))
    bass = .23 * np.sin(2 * np.pi * 83 * t) * (t >= 2.45) * (t < 3.78)
    v = np.arange(60_000) / 30_000
    voice = .2 * np.sin(2 * np.pi * (227 * v + 3 * v * v)) * (v > .16) * (v < 1.02)
    master = t.copy() * 0
    master += drums + bass
    master += np.interp(t - 3.55, v, voice, left=0, right=0)
    audio = folder / "Fixture.wav"
    write_wav(audio, rate, master)
    write_wav(folder / "Fixture (Drums).wav", rate, drums)
    write_wav(folder / "Fixture - Bass.wav", rate, bass)
    write_wav(folder / "Voice.wav", 30_000, voice)
    declared = [{"id": "drums", "role": "drums", "path": "Fixture (Drums).wav"},
                {"id": "bass", "role": "bass", "path": "Fixture - Bass.wav"},
                {"id": "voice", "role": "vocals", "path": "Voice.wav", "offsetUs": 3_550_000}]
    audio.with_suffix(".stems.json").write_text(json.dumps(
        {"version": 1, "masterSHA256": stem_evidence.identity(audio), "stems": declared}))
    return audio


@unittest.skipUnless(FFMPEG and importlib.util.find_spec("numpy"), "FFmpeg and optional NumPy required")
class AutomationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.audio = fixture(self.root)
        self.ffprobe = platform_support.find_ffprobe(FFMPEG)
        self.cache = self.root / "cache"

    def prepare(self):
        stems, warnings = stem_evidence.sources(self.audio, "automatic", self.ffprobe)
        self.assertEqual(warnings, [])
        return stem_evidence.analyse(stems, self.cache, FFMPEG, "detailed")

    def test_feature_clock_and_pitch(self):
        import numpy as np
        evidence = self.prepare()
        rows = evidence["sources"]
        self.assertEqual(rows["voice"]["sampleRate"], 30_000)
        self.assertEqual(rows["voice"]["offsetUs"], 3_550_000)
        beats = [event for event in rows["drums"]["events"] if event["kind"] == "beat-candidate"]
        self.assertTrue(any(abs(beat["time"] - 1_000_000) <= 35_000 for beat in beats), beats)
        self.assertAlmostEqual(rows["drums"]["features"]["localTempo"][110], 120, delta=5)
        self.assertAlmostEqual(np.median(rows["bass"]["features"]["pitchHz"][270:350]), 83, delta=1)
        self.assertGreater(np.median(rows["voice"]["features"]["pitchConfidence"][30:80]), .8)
        self.assertTrue((rows["master"]["features"]["pitchHz"] == 0).all())
        entrance = next(event for event in rows["voice"]["events"] if event["kind"] == "vocal-entrance")
        self.assertAlmostEqual(entrance["time"], 3_710_000, delta=65_000)
        self.assertTrue(any(event["kind"] == "silence" for event in rows["master"]["events"]))

    def test_independent_inputs_anticipation_and_cue_clock(self):
        import numpy as np
        evidence = self.prepare()
        routes = [visual_automation.route("drums", "event:transient", "image", "scale", .04, offset=-.12,
                                          hold=.055, attack=.02, release=.07),
                  visual_automation.route("bass", "intensity", "image", "distortion", .5),
                  visual_automation.route("voice", "activity", "visor", "glow", .5)]
        settings = {"automationPreset": "electronic", "automationRoutes": routes}
        words = [{"text": "test", "start": 3.7, "end": 4.2}]
        recipe = render_composition.recipe({"width": 1920, "height": 1080}, 5, "art.png",
                                          "lyrics.ass", "visor.ass", settings=settings, evidence=evidence, words=words)
        other = render_composition.recipe({"width": 1920, "height": 1080}, 5, "art.png",
                                         "lyrics.ass", "visor.ass", settings=settings, evidence=evidence, words=words, fps=30)
        self.assertEqual(recipe["cues"], other["cues"])
        self.assertEqual(recipe["signals"], other["signals"])
        self.assertEqual(recipe["cues"][0]["start"], 3_700_000)

        def at(index, time):
            rows = recipe["signals"][index]["values"]
            return np.interp(time, [row["time"] for row in rows], [row["value"] for row in rows])

        self.assertGreater(at(0, 410_000), .05)
        self.assertLess(at(0, 4_090_000), .01)
        self.assertGreater(at(1, 2_900_000), .5)
        self.assertLess(at(1, 900_000), .01)
        self.assertGreater(at(2, 4_100_000), .6)
        self.assertLess(at(2, 3_330_000), .01)

    def test_discovery_ambiguity_and_duration(self):
        import numpy as np
        self.audio.with_suffix(".stems.json").unlink()
        write_wav(self.root / "Fixture Drums.wav", 24_000, np.zeros(48_000))
        write_wav(self.root / "Fixture (Vocals).wav", 24_000, np.zeros(48_000))
        stems, warnings = stem_evidence.sources(self.audio, "supplied", self.ffprobe)
        self.assertEqual(set(s["id"] for s in stems), {"master", "bass"})
        self.assertTrue(any(message.startswith("Choose a drums") for message in warnings))
        self.assertTrue(any("duration differs" in message for message in warnings))
        stems, warnings = stem_evidence.sources(self.audio, "master", self.ffprobe)
        self.assertEqual(len(stems), 1)
        self.assertFalse(warnings)

    def test_stem_forge_export_hashes(self):
        self.audio.with_suffix(".stems.json").unlink()
        drum = self.root / "Fixture (Drums).wav"
        metadata = self.root / "fixture.stemforge.json"
        metadata.write_text(json.dumps({"format": "stem-forge-export", "formatVersion": 1,
            "outputs": [{"kind": "master", "file": self.audio.name, "sha256": stem_evidence.identity(self.audio)},
                        {"kind": "stem", "group": "drums", "file": drum.name, "sha256": stem_evidence.identity(drum)},
                        {"kind": "stem", "group": "bass", "file": "Fixture - Bass.wav", "sha256": "wrong"}]}))
        tracks, warnings = stem_evidence.sources(self.audio, "automatic", self.ffprobe)
        self.assertEqual([(track["id"], track["origin"]) for track in tracks],
                         [("master", "master"), ("drums", "stem-forge")])
        self.assertEqual(len(warnings), 1)
        self.assertIn("SHA-256", warnings[0])

    def test_lyric_free_preparation_keeps_offset_audio_off_the_word_clock(self):
        import numpy as np
        import app
        offset_file = self.root / "Voice.wav"
        write_wav(self.root / "Fixture_(Vocals).wav", 24_000, np.zeros(120_000))
        with patch("app.evidence_cache", return_value=str(self.cache)), patch("app.vocal_stem_for") as separator:
            result = app.prepare_item({"log": []}, {"audio": str(self.audio), "recognise": False},
                                      {**app.DEFAULTS, "stemMode": "supplied", "automationPreset": "vocalist"},
                                      workspace=str(self.root))
        separator.assert_not_called()
        self.assertIsNone(result["companions"]["vocals"])
        self.assertEqual(result["evidence"]["sources"]["voice"]["path"], str(offset_file.resolve()))
        self.assertTrue(result["settings"]["lyricFree"])

    def test_caches_recover_and_preserve_analysis_on_edit(self):
        first = self.prepare()
        second = self.prepare()
        self.assertTrue(all(not stage["cached"] for stage in first["stats"]))
        self.assertTrue(all(stage["cached"] for stage in second["stats"]))
        for path in (self.cache / "features").glob("*.npz"):
            path.write_bytes(b"PK\x03\x04broken")
        third = self.prepare()
        self.assertTrue(all(not stage["cached"] for stage in third["stats"]))
        settings = {"automationPreset": "electronic"}
        visual_automation.compile_routes(third, settings)
        before = {path: path.stat().st_mtime_ns for path in self.cache.rglob("*") if path.is_file()}
        visual_automation.compile_routes(third, {**settings, "automationIntensity": .6})
        self.assertEqual(before, {path: path.stat().st_mtime_ns for path in self.cache.rglob("*") if path.is_file()})
        self.assertGreater(stem_evidence.cache_usage(self.cache)["features"], 0)
        stem_evidence.clear_cache(self.cache)
        self.assertEqual(stem_evidence.cache_usage(self.cache), {})

    def test_curve_limits_and_compression(self):
        import numpy as np
        data = np.sin(np.arange(420) / 21) * .2
        data[52] = 1
        rows = visual_automation.points(data, 20_000)
        reconstructed = np.interp(np.arange(len(data)) * 20_000, [r["time"] for r in rows], [r["value"] for r in rows])
        self.assertLess(float(np.max(abs(reconstructed - data))), .002)
        self.assertLess(len(rows), len(data) / 2)
        route = visual_automation.route("master", "energy", "image", "scale", 100, offset=-100, gain=float("nan"))
        parsed = visual_automation.sanitise(route)
        self.assertEqual((parsed["amount"], parsed["offset"], parsed["gain"]), (8, -12, 1))
        self.assertIsNone(visual_automation.sanitise({**route, "parameter": {}}))
