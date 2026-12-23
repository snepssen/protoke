import unittest
from unittest.mock import patch

import face_render
import face_shapes
import face_visemes


class RestingProfile(unittest.TestCase):
    def setUp(self):
        self.rest = face_shapes.Mouth(.96, 0, .12, -.95, 0, 1.2)
        self.words = [dict(text='a', start=.4, end=1.),
                      dict(text='o', start=4.2, end=4.65)]

    def test_direct_and_seekable(self):
        keys = face_visemes.mouth_keyframes(self.words, resting_mouth=self.rest)
        hint = 0
        for t in (1, 1.14, 2, 4.1, 5, 0, 4.11, 1, 0):
            mouth, hint = face_visemes.mouth_at(keys, t, hint)
            self.assertEqual(mouth.values(), face_visemes.mouth_at(keys, t)[0].values())
            if t in (0, 1.14, 2, 5):
                self.assertAlmostEqual(mouth.skew, self.rest.skew)
            elif t == 1:
                self.assertAlmostEqual(mouth.skew, (1-.78*mouth.aperture)*self.rest.skew)
            else:
                self.assertLess(mouth.skew, -.5)

    def test_vocal_only(self):
        class Voice:
            def segments(self, *args, **kwargs):
                return [(1., 2.)]

            def level_at(self, t):
                return .6

        keys = face_visemes.mouth_keyframes([], vocals=Voice(), resting_mouth=self.rest)
        for t in (0, 3):
            self.assertIs(face_visemes.mouth_at(keys, t)[0], self.rest)

    def test_short_gap_and_closure(self):
        words = [dict(text='m', start=1, end=1.2), dict(text='a', start=1.3, end=1.5)]
        keys = face_visemes.mouth_keyframes(words, resting_mouth=self.rest)
        self.assertEqual(face_visemes.mouth_at(keys, 1.1)[0].aperture, 0.)
        self.assertEqual(face_visemes.mouth_at(keys, 1.25)[0].skew, self.rest.skew * .22)

    def test_render_uses_selected_face(self):
        dials = dict(mouth=dict(skew=-.95, curve=.12), sharpness=.3)
        with patch.object(face_render, 'face_shapes_for', wraps=face_render.face_shapes_for) as draw:
            face_render.build_face_ass([], 1., dials=dials)
            for call in draw.call_args_list:
                self.assertEqual(call.args[0].mouth.skew, -.95)
                self.assertEqual(call.args[0].sharpness, .3)

    def test_open_lens_retains_tilt(self):
        mouth = self.rest.blended(face_shapes.VISEMES['ah'], .3)
        outline = face_render.mouth_outline(mouth)[0]
        self.assertLess(min(outline)[1], max(outline)[1])

    def test_editor_loop_endpoints(self):
        import face_preview
        import face_presets
        face = face_presets.to_face(dict(mouth=dict(width=.97, skew=-.95, aperture=.1)))
        for phase in (0., 1.):
            for actual, expected in zip(face_preview._mouth_at(face, phase).values(),
                                        face.mouth.values()):
                self.assertAlmostEqual(actual, expected)

    def test_idle_movement_joins(self):
        import re
        for style in ('matrix', 'solid'):
            doc, _, _ = face_render.build_face_ass(
                self.words, 5.6, motion=1., tempo=103, style=style,
                dials=dict(mouth=dict(skew=-.95, curve=.12)))
            moves = [row.split(',') for row in re.findall(r'\\move\(([^)]+)\)', doc)]
            self.assertGreater(len(moves), 10)
            for x, y in zip(moves, moves[1:]):
                self.assertEqual(x[2:], y[:2])

    def test_no_reset_inside_vocal_fill(self):
        class Voice:
            def segments(self, start, end, **kwargs):
                return [(1.02, 2.)] if start == 1. else []

            def level_at(self, t):
                return .65

        words = [dict(text='a', start=.6, end=1.), dict(text='a', start=2.02, end=2.4)]
        keys = face_visemes.mouth_keyframes(words, vocals=Voice(), resting_mouth=self.rest)
        for frame in range(90, 211):
            mouth, _ = face_visemes.mouth_at(keys, frame / 100)
            self.assertGreater(mouth.aperture, .65)
            self.assertAlmostEqual(mouth.skew, self.rest.skew * .22)
        self.assertAlmostEqual(face_visemes.mouth_at(keys, 3.)[0].skew, -.95)
