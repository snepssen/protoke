import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

try:
    import numpy as np
except ImportError as missing:
    raise unittest.SkipTest("needs the optional NumPy") from missing

import director
import app
import artwork
import music_structure
import render_composition
import stem_evidence


def synthetic_evidence(bpm=120.0, seconds=96.0, step_us=20_000):
    """A kick on every beat, louder 16-64 s and 80-96 s, quiet otherwise."""
    step = step_us / 1e6
    n = int(seconds / step)
    t = np.arange(n) * step
    loud = ((t >= 16) & (t < 64)) | (t >= 80)
    level = np.where(loud, 1.0, 0.25)
    phase = (t * bpm / 60) % 1
    kick = np.exp(-phase * 25) * level
    features = {name: (0.05 + 0.3 * level).astype(np.float32) for name in stem_evidence.BANDS}
    features.update(
        rms=(0.05 + 0.4 * kick).astype(np.float32), bass=(0.02 + 0.5 * kick).astype(np.float32),
        bassFlux=np.maximum(0, np.diff(kick, prepend=0)).astype(np.float32),
        flux=np.maximum(0, np.diff(kick, prepend=0)).astype(np.float32),
        trebleFlux=np.zeros(n, np.float32), centroid=(1500 + 1500 * level).astype(np.float32),
        flatness=(0.2 + 0.1 * level).astype(np.float32), pitch=np.zeros(n, np.float32),
        energy=level.astype(np.float32), intensity=level.astype(np.float32),
        activity=level.astype(np.float32), density=(0.2 + 0.6 * level).astype(np.float32))
    return {"stepUs": step_us, "durationUs": int(seconds * 1e6),
            "sources": {"master": {"role": "master", "features": features, "signature": "synthetic"}}}


class StructureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.structure = music_structure.build(synthetic_evidence())

    def test_tempo_and_beats(self):
        self.assertAlmostEqual(self.structure["tempo"]["bpm"], 120, delta=3)
        beats = [e for e in self.structure["events"] if e["kind"] == "beat"]
        self.assertGreater(len(beats), 170)

    def test_sections_cover_the_song_on_the_master_clock(self):
        sections = self.structure["sections"]
        self.assertEqual(sections[0]["start"], 0)
        self.assertAlmostEqual(sections[-1]["end"], 96, delta=0.5)
        for a, b in zip(sections, sections[1:]):
            self.assertAlmostEqual(a["end"], b["start"], places=6)

    def test_channels_share_one_grid(self):
        lengths = {len(v) for v in self.structure["channels"].values()}
        self.assertEqual(len(lengths), 1)
        json.dumps(self.structure)


class DirectorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.structure = music_structure.build(synthetic_evidence())
        cls.cache = tempfile.TemporaryDirectory()

    @classmethod
    def tearDownClass(cls):
        cls.cache.cleanup()

    def compile(self, plan):
        return director.compile_plan(plan, self.structure, cache=self.cache.name, duration=96.0,
                                     lyrics=None, acoustic=False)

    def test_artwork_changes_invalidate_plan_without_reanalysing_audio(self):
        root = Path(self.cache.name)
        audio = root / "scene-cache.wav"
        cover = root / "scene-cache.png"
        audio.write_bytes(b"master")
        cover.write_bytes(b"first artwork")
        settings = app.studio_settings({"director": True, "directorSeed": 11})
        analysis = {"version": 4, "subject": None, "method": "none", "source": {"width": 400, "height": 200},
                    "protection": {"mode": "stationary-source", "text": []}}
        prepared = {"audio": str(audio), "defaultCover": True, "structure": self.structure,
                    "evidence": {}, "acoustic": "acoustic-cache"}
        sidecar = audio.with_suffix(".scene.json")

        def replan():
            direction = app.direction_for({"log": []}, prepared, settings)
            return direction["plan"], json.loads(sidecar.read_text())["key"]

        with mock.patch.object(artwork, "analyse", return_value=analysis), \
                mock.patch.object(app.acoustic_performance, "analyse") as acoustic, \
                mock.patch.object(app.music_structure, "analyse") as structure:
            original, initial = replan()
            self.assertEqual(original["background"], "procedural")
            prepared.update(cover=str(cover), defaultCover=False)
            supplied, first = replan()
            self.assertEqual(supplied["background"], "artwork")
            self.assertNotEqual(first, initial)
            cover.write_bytes(b"replacement artwork")
            _, replaced = replan()
            self.assertNotEqual(replaced, first)
            analysis["protection"]["text"] = [[[0.1, 0.1], [0.7, 0.1], [0.5, 0.2]]]
            saved, updated = replan()
            self.assertNotEqual(updated, replaced)
            self.assertEqual(replan(), (saved, updated))
            artwork.protection_path(cover).write_bytes(b"manual mask")
            _, new_mask = replan()
            self.assertNotEqual(new_mask, updated)
            settings["directorSeed"] = 12
            _, seed = replan()
            self.assertNotEqual(seed, new_mask)
            prepared["defaultCover"] = True
            self.assertEqual(replan()[0]["background"], "procedural")
            acoustic.assert_not_called()
            structure.assert_not_called()

    def test_protected_art_is_stationary_and_composited_before_lyrics(self):
        root = Path(self.cache.name).resolve()
        plate, overlay, lyrics = (str(root / name) for name in ("cover.png", "protected.png", "lyrics.ass"))
        art = {"source": {"width": 1600, "height": 900}, "lightPoints": [{"x": 0.2, "y": 0.3, "rgb": [1, 0.4, 0.2]}],
               "protection": {"mode": "stationary-source", "plate": plate, "overlay": overlay}}
        for reduced in (False, True):
            plan = director.plan(self.structure, width=1080, height=1920, artwork=art, aesthetic="wild",
                                 creativity="maximum", reduced_motion=reduced)
            layers, _ = director.compile_plan(plan, self.structure, artwork=art, cache=str(root), duration=96, lyrics=lyrics)
            self.assertEqual([layer['asset'] for layer in layers[-2:]], [overlay, lyrics])
            plate_layer = next(layer for layer in layers if layer.get("asset") == plate)
            self.assertEqual(plate_layer["rect"], layers[-2]["rect"])
            for layer in (plate_layer, layers[-2]):
                self.assertFalse(any(key in layer for key in ("curves", "routes", "values")))
            self.assertEqual(any(layer["kind"] == "particles" for layer in layers), not reduced)

    def test_text_contour_preserves_quadrilateral_geometry(self):
        mask = np.zeros((100, 100), dtype=bool)
        artwork.fill_polygon(mask, [(0.2, 0.5), (0.5, 0.2), (0.8, 0.5), (0.5, 0.8)])
        self.assertTrue(mask[50, 50])
        self.assertFalse(mask[23, 23])
        self.assertGreater(mask.sum(), 1700)
        self.assertLess(mask.sum(), 1900)

    def test_same_seed_reproduces_the_plan_and_recipe(self):
        a = director.plan(self.structure, seed=7, has_artwork=False)
        b = director.plan(self.structure, seed=7, has_artwork=False)
        self.assertEqual(a, b)
        self.assertEqual(self.compile(a), self.compile(b))

    def test_new_seeds_give_different_arrangements(self):
        plans = {json.dumps([(s["motif"], s["palette"]) for s in director.plan(
            self.structure, seed=seed, creativity="high", has_artwork=False)["scenes"]]) for seed in range(1, 9)}
        self.assertGreater(len(plans), 2)

    def test_controls_change_different_things(self):
        base = dict(seed=3, has_artwork=False)
        low = director.plan(self.structure, intensity="low", **base)
        high = director.plan(self.structure, intensity="maximum", **base)
        self.assertEqual([s["motif"] for s in low["scenes"]], [s["motif"] for s in high["scenes"]])
        amount = lambda p: max(abs(r["amount"]) for l in self.compile(p)[0] for r in l.get("routes", ()))
        self.assertGreater(amount(high), 2 * amount(low))
        plain = director.plan(self.structure, creativity="low", **base)
        self.assertTrue(all(s["motif"] == "none" for s in plain["scenes"]))
        simple = director.plan(self.structure, aesthetic="simple", **base)
        wild = director.plan(self.structure, aesthetic="wild", **base)
        self.assertNotEqual(simple["palette"], wild["palette"])

    def test_recipe_respects_renderer_and_comfort_limits(self):
        for aesthetic in director.AESTHETICS:
            plan = director.plan(self.structure, aesthetic=aesthetic, intensity="maximum", creativity="maximum",
                                 seed=5, has_artwork=False)
            layers, signals = self.compile(plan)
            self.assertLessEqual(len(layers), 64)
            for layer in layers:
                self.assertNotIn("mask", layer)
                self.assertLessEqual(len(layer.get("routes", ())), 48)
                for route in layer.get("routes", ()):
                    if route["parameter"] == "exposure":
                        self.assertLessEqual(route["amount"], plan["limits"]["maxExposureStep"])
                for points in (layer.get("curves") or {}).values():
                    times = [p["time"] for p in points]
                    self.assertEqual(times, sorted(set(times)))
                    self.assertTrue(all(abs(p["value"]) <= 64 for p in points))
            for signal in signals:
                times = [p["time"] for p in signal["values"]]
                self.assertEqual(times, sorted(set(times)))
            pulse = next(s for s in signals if s["id"] == "drive.pulse")
            peaks = [p for i, p in enumerate(pulse["values"][1:-1], 1)
                     if p["value"] > 0.5 and p["value"] >= pulse["values"][i - 1]["value"]
                     and p["value"] >= pulse["values"][i + 1]["value"]]
            self.assertLessEqual(len(peaks) / 96.0, 3.0)

    def test_camera_never_reveals_the_frame_edge(self):
        import math
        plan = director.plan(self.structure, seed=9, aesthetic="wild", intensity="maximum", has_artwork=False)
        layers, _ = self.compile(plan)
        cam = layers[0]["curves"]
        def value(key, t):  # linear, as the renderers interpolate
            pts = cam[key]
            times = [p["time"] for p in pts]
            return float(np.interp(t, times, [p["value"] for p in pts]))
        for t in range(0, 96_000_000, 250_000):
            rot, x, y, sc = (value(k, t) for k in ("rotation", "x", "y", "scale"))
            needed = abs(math.cos(rot)) + 16 / 9 * abs(math.sin(rot)) + 2 * max(abs(x), abs(y))
            self.assertGreaterEqual(sc + 0.001, needed, t)

    def test_reduced_motion_stills_the_camera(self):
        plan = director.plan(self.structure, seed=2, intensity="maximum", reduced_motion=True, has_artwork=False)
        self.assertTrue(all(s["camera"] == "still" for s in plan["scenes"]))
        self.assertEqual(plan["limits"]["cameraTravel"], 0.0)

    def test_unlabelled_vocals_animate_a_glyph_not_text(self):
        structure = json.loads(json.dumps(self.structure))
        n = len(structure["channels"]["energy"])
        structure["channels"]["unlabelledVocal"] = [1.0 if 400 < i < 600 else 0.0 for i in range(n)]
        structure["channels"]["vocalActivity"] = structure["channels"]["unlabelledVocal"]
        plan = director.plan(structure, seed=1, acoustic=True, has_artwork=False)
        layers, _ = director.compile_plan(plan, structure, cache=self.cache.name, duration=96.0, acoustic=True)
        glyph = [l for l in layers if any(r["signal"] == "vocal.unlabelled" for r in l.get("routes", ()))]
        self.assertEqual(len(glyph), 1)
        self.assertEqual(glyph[0]["kind"], "image")
        self.assertFalse(any(l["kind"] == "text" for l in layers))

    def test_themes_are_keyword_matches_only_at_higher_creativity(self):
        words = [{"text": w} for w in ("Snow", "falls", "on", "the", "frozen", "street")]
        self.assertEqual(director.plan(self.structure, words=words, creativity="moderate")["themes"], [])
        themes = director.plan(self.structure, words=words, creativity="high")["themes"]
        self.assertEqual(themes[0]["method"], "keyword match")
        self.assertIn("snow", themes[0]["matched"])

    def test_directed_recipe_is_used_only_when_enabled(self):
        plan = director.plan(self.structure, seed=4, has_artwork=False)
        direction = {"plan": plan, "structure": self.structure, "cache": self.cache.name}
        profile = {"width": 1280, "height": 720}
        on = render_composition.directed_recipe(profile, 96.0, None, None, None, None, direction)
        self.assertEqual(on["seed"], 4)
        self.assertTrue(on["signals"])
        with tempfile.NamedTemporaryFile(suffix=".png") as cover:
            legacy = render_composition.recipe(profile, 96.0, cover.name, None, settings={"director": False},
                                               direction=direction)
        self.assertEqual(legacy["layers"][0]["asset"], str(Path(cover.name).resolve()))

    def test_cut_out_moves_with_its_background(self):
        png = Path(self.cache.name) / "pixel.png"
        director._png(png, np.ones((4, 4, 4)))
        art = {"subject": str(png), "background": str(png), "rim": [str(png)] * 2}
        for reduced in (False, True):
            plan = director.plan(self.structure, aesthetic="elegant", intensity="maximum", creativity="maximum",
                                 seed=3, artwork=art, has_artwork=True, reduced_motion=reduced)
            layers, _ = director.compile_plan(plan, self.structure, cover=str(png), artwork=art,
                                              cache=self.cache.name, duration=96.0, lyrics=None, acoustic=False)
            bg = next(l for l in layers if l.get("asset") == str(png) and "rect" not in l)
            cut = [l for l in layers if l.get("asset") == str(png)][1]
            # same pulses and zoom, so the plate's filled margin is never uncovered
            self.assertEqual(cut["routes"], bg["routes"])
            self.assertFalse(any(r["parameter"] == "distortion" for r in bg["routes"]))
            self.assertEqual(cut["curves"]["scale"], bg["curves"]["scale"])
            for key in ("x", "y"):
                for a, b in zip(cut["curves"].get(key, []), bg["curves"].get(key, [])):
                    self.assertLessEqual(abs(a["value"] - b["value"]), 0.006 if not reduced else 0.0)

    def test_frame_aligned_motifs_never_move_inwards(self):
        for aesthetic in director.AESTHETICS:
            plan = director.plan(self.structure, aesthetic=aesthetic, intensity="maximum", creativity="maximum",
                                 seed=5, has_artwork=False)
            for layer in self.compile(plan)[0]:
                if "motif" in str(layer.get("asset")) and "rotation" not in layer.get("curves", {}):
                    self.assertFalse(any(r["parameter"] in ("scale", "x", "y") for r in layer.get("routes", ())))
                    self.assertEqual(layer["values"]["scale"], 1.0)

    def test_party_limits_do_not_block_a_directed_export(self):
        from unittest import mock
        party = {"visualMode": "party", "partyEffect": "shuffle", "motionControls": {"frame": True}}
        with mock.patch.object(render_composition, "capabilities", return_value={"ready": True}):
            self.assertIn("Shuffle", render_composition.incompatible(party, 200))
            self.assertIsNone(render_composition.incompatible({**party, "director": True}, 200))
            self.assertIsNone(render_composition.incompatible({**party, "extremeMode": True, "director": True}, 200))


if __name__ == "__main__":
    unittest.main()
