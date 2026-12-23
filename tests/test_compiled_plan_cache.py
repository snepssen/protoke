"""A director recipe compiled once is reused exactly across per-preview asset paths."""
import json
import tempfile
import unittest
from pathlib import Path

try:
    import numpy  # noqa: F401
except ImportError as missing:
    raise unittest.SkipTest("needs the optional NumPy") from missing

import director
import music_structure
import render_composition
from director_inputs import Inputs
from test_director import synthetic_evidence


class CompiledPlanCacheTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        structure = music_structure.build(synthetic_evidence(seconds=40.0))
        words = [dict(text="love", start=1.0 + i, end=1.6 + i) for i in range(30)]
        inputs = Inputs.from_analysis(structure, words, character={"enabled": True})
        settings = {"compositionMode": "protogen", "face": True, "lineCount": 2}
        layout = director.composition_layout(settings, None, words, 1920, 1080, has_artwork=False)
        plan = director.plan26(inputs, intensity="high", creativity="high", aesthetic="wild", seed=5, composition=layout)
        cls.direction = {"plan": plan, "structure": inputs.structure, "artwork": None, "acoustic": True,
                         "cache": cls.folder.name}

    @classmethod
    def tearDownClass(cls):
        cls.folder.cleanup()

    def direct(self, lyrics, face, equaliser):
        return director.compile_plan(self.direction["plan"], self.direction["structure"], cover=None, lyrics=lyrics,
                                     face=face, equaliser=equaliser, artwork=None, acoustic=True,
                                     cache=self.direction["cache"], duration=40.0)

    def test_reuse_with_new_paths_equals_a_fresh_compile(self):
        render_composition._COMPILED.clear()
        first = render_composition.compiled_plan(self.direction, None, "/tmp/a/lyrics.ass", "/tmp/a/face.ass", None, 40.0)
        self.assertEqual(json.dumps(first), json.dumps(self.direct("/tmp/a/lyrics.ass", "/tmp/a/face.ass", None)))
        again = render_composition.compiled_plan(self.direction, None, "/tmp/b/lyrics.ass", "/tmp/b/face.ass", None, 40.0)
        self.assertEqual(len(render_composition._COMPILED), 1)
        self.assertEqual(json.dumps(again), json.dumps(self.direct("/tmp/b/lyrics.ass", "/tmp/b/face.ass", None)))
        self.assertNotIn("__protoke", json.dumps(again))

    def test_layer_presence_is_part_of_the_key(self):
        render_composition._COMPILED.clear()
        with_face = render_composition.compiled_plan(self.direction, None, "/tmp/l.ass", "/tmp/f.ass", None, 40.0)
        without = render_composition.compiled_plan(self.direction, None, "/tmp/l.ass", None, "/tmp/eq.ass", 40.0)
        self.assertEqual(json.dumps(without), json.dumps(self.direct("/tmp/l.ass", None, "/tmp/eq.ass")))
        self.assertNotEqual(json.dumps(with_face), json.dumps(without))

    def test_a_new_plan_compiles_again(self):
        render_composition._COMPILED.clear()
        render_composition.compiled_plan(self.direction, None, "/tmp/l.ass", None, None, 40.0)
        other = {**self.direction, "plan": {**self.direction["plan"], "seed": 6}}
        render_composition.compiled_plan(other, None, "/tmp/l.ass", None, None, 40.0)
        self.assertEqual(len(render_composition._COMPILED), 2)

    def test_deleted_cached_images_are_made_again(self):
        render_composition._COMPILED.clear()
        layers, _ = render_composition.compiled_plan(self.direction, None, "/tmp/l.ass", None, None, 40.0)
        made = [Path(layer["asset"]) for layer in layers if str(layer.get("asset", "")).startswith(self.folder.name)]
        for path in made:
            path.unlink()
        layers, _ = render_composition.compiled_plan(self.direction, None, "/tmp/l.ass", None, None, 40.0)
        self.assertTrue(all(path.is_file() for path in made))


if __name__ == "__main__":
    unittest.main()
