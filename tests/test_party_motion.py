import array
import math
from pathlib import Path
import tempfile
import unittest

import party_motion as motion


class PartyMotionTests(unittest.TestCase):
    def test_motion_cycles_and_eases_across_two_beats(self):
        plan = motion.Plan(tuple(i * 0.5 for i in range(60)))
        for index, name in enumerate(motion.MOTIONS):
            self.assertEqual(plan.mix(index * 4)[1], name)
        self.assertEqual(plan.mix(4.0)[:3], ("bounce", "pulse", 0.0))
        self.assertEqual(plan.mix(4.5)[:3], ("bounce", "pulse", 0.5))
        self.assertEqual(plan.mix(5.0)[:3], ("bounce", "pulse", 1.0))
        self.assertEqual(plan.mix(28.0)[:3], ("stretch", "bounce", 0.0))

    def test_bounce_starts_on_beats_and_respects_tempo(self):
        slow = motion.Plan((0, 0.75, 1.5, 2.25))
        fast = motion.Plan((0, 0.4, 0.8, 1.2))
        self.assertFalse(motion._weights(slow, 0.75, 1.0))
        self.assertFalse(motion._weights(fast, 0.4, 1.0))
        self.assertAlmostEqual(slow.mix(0.375)[3], 0.5)
        self.assertAlmostEqual(fast.mix(0.20)[3], 0.5)
        self.assertGreater(motion._weights(slow, 0.375, 1)["bounce"],
                           motion._weights(fast, 0.2, 1)["bounce"])
        self.assertEqual(motion.beat_length((0, 0.4, 0.8, 2.2), 2), 0.4)

    def test_vhs_is_one_brief_event_and_gradients_reach_the_whole_frame(self):
        beats = [i * 0.5 for i in range(31)]
        strength = [(i / 80, 0.7) for i in range(1280)]
        plan = motion.Plan.from_audio(strength, beats)
        self.assertIn(plan.vhs, beats)
        self.assertEqual(plan.vhs_phase(plan.vhs - 0.01)[1], 0)
        self.assertGreater(plan.vhs_phase(plan.vhs + 0.15)[1], 0.9)
        self.assertEqual(plan.vhs_phase(plan.vhs + 0.40)[1], 0)
        self.assertEqual(plan.vhs_phase(plan.vhs + 4)[1], 0)
        middle = motion._spatial_fields(0, 0, 1080)
        rim = motion._spatial_fields(0.95, 0.65, 1080)
        self.assertGreater(math.hypot(*middle["bloom"]), 0)
        self.assertGreater(math.hypot(*rim["bloom"]), 0)
        self.assertLess(math.hypot(*middle["bounce"]), math.hypot(*rim["bounce"]))

    def test_single_motion_and_shuffle_subset_keep_their_own_scope(self):
        plan = motion.Plan(tuple(i * 0.5 for i in range(60)), vhs=4)
        single = plan.select("crest", 10)
        self.assertEqual(single.used(0, 30), ["crest"])
        self.assertIsNone(single.vhs)
        enabled = ["bloom", "roll"]
        shuffle = plan.select("shuffle", 10, enabled, speed=0.5)
        self.assertEqual(shuffle, plan.select("shuffle", 10, enabled, speed=0.5))
        self.assertEqual(set(shuffle.used(0, 30)), set(enabled))
        self.assertEqual(shuffle.beats[1] - shuffle.beats[0], 1)
        self.assertIsNone(shuffle.vhs)
        vhs = plan.select("vhs", 10)
        self.assertEqual(vhs.used(0, 30), ["vhs"])
        self.assertIsNone(vhs.mix(0))

    def test_map_before_the_first_beat_is_stationary(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "motion.raw"
            source = motion.write_map(path, {"width": 320, "height": 180},
                                      motion.Plan((0.2, 0.7, 1.2)), 1.0)
            raw = path.read_bytes()
        frame_bytes = 4 * source.columns * source.rows
        self.assertEqual(len(raw), 60 * frame_bytes)
        self.assertEqual(raw[:frame_bytes], raw[6 * frame_bytes:7 * frame_bytes])
        self.assertNotEqual(raw[:frame_bytes], raw[27 * frame_bytes:28 * frame_bytes])

    def test_crest_moves_outward_while_centre_and_edges_keep_moving(self):
        profile = {"width": 640, "height": 360}
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "crest.raw"
            source = motion.write_map(path, profile, motion.Plan((0, .5), order=("crest",)), .5)
            samples = array.array("H")
            samples.frombytes(path.read_bytes())
        stride = 2 * source.columns * source.rows
        row = round((profile["height"] / 2 + source.step / 2 + 1) / source.step)

        def movement(frame, position):
            col = round((position * (profile["width"] - 1) + source.step / 2 + 1) / source.step)
            index = row * source.columns + col
            return abs(samples[frame * stride + index] - samples[index])

        self.assertGreater(movement(10, .72), movement(20, .72))
        self.assertGreater(movement(20, .99), movement(10, .99))
        self.assertGreater(movement(10, .5), 0)
        self.assertGreater(movement(10, .99), 0)
