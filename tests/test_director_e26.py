"""Regression coverage for the E26 planning and presentation contract."""
import json
import unittest

try:
    import numpy as np
except ImportError as missing:
    raise unittest.SkipTest("needs the optional NumPy") from missing

import director
from director_inputs import Inputs, identity, native_pitch, snapshot, valid_snapshot
import music_structure
from test_director import synthetic_evidence


class E26Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.structure = music_structure.build(synthetic_evidence())
        cls.words = [dict(text="held", start=1.5, end=2.8, manual=True)]
        cls.inputs = Inputs.from_analysis(cls.structure, cls.words, identity_data={"cover": "art"},
                                         character={"enabled": True})

    def test_seed_and_intensity_leave_the_word_clock_and_motif_selection_intact(self):
        before = identity(self.words)
        a = director.plan26(self.inputs, seed=7, intensity="low")
        b = director.plan26(self.inputs, seed=7, intensity="maximum")
        self.assertEqual(a, director.plan26(self.inputs, seed=7, intensity="low"))
        self.assertEqual(a["layout"], b["layout"])
        self.assertEqual([s["motif"] for s in a["scenes"]], [s["motif"] for s in b["scenes"]])
        self.assertGreater(b["limits"]["cameraTravel"], a["limits"]["cameraTravel"])
        self.assertEqual(identity(self.words), before)

    def test_layout_has_separate_art_and_text_regions_in_both_orientations(self):
        for width, height in ((1920,1080),(1080,1920)):
            p = director.plan26(self.inputs,width=width,height=height)
            ax,ay,aw,ah = p["layout"]["artFrame"]
            tx,ty,tw,th = p["layout"]["lyrics"]
            self.assertTrue(ax+aw<=tx or tx+tw<=ax or ay+ah<=ty or ty+th<=ay)

    def test_keeps_locked_choices_when_regenerating_and_checks_snapshot_identity(self):
        a = director.plan26(self.inputs, seed=7)
        b = director.plan26(self.inputs, seed=8, previous=a, locks=("palette","layout","character"))
        self.assertNotEqual(a["seed"],b["seed"])
        for key in ("layout","palette"):
            self.assertEqual(a[key],b[key])
        self.assertEqual([s["character"] for s in a["scenes"]],[s["character"] for s in b["scenes"]])
        record = json.loads(json.dumps(snapshot(self.inputs,b,"song")))
        self.assertTrue(valid_snapshot(record,"song"))
        self.assertFalse(valid_snapshot(record,"changed"))
        record["structure"]["channels"]["energy"].append(.5)
        self.assertFalse(valid_snapshot(record,"song"))

    def test_off_and_reduced_motion_disable_lyric_movement(self):
        for settings in (dict(pitch="off"),dict(reduced_motion=True)):
            p = director.plan26(self.inputs,**settings)
            self.assertFalse(any(s["typography"]["pitchFollow"] for s in p["scenes"]))
        self.assertLess(director.plan26(self.inputs)["limits"]["maxExposureStep"],
                        director.plan26(self.inputs,reduced_flashing=False)["limits"]["maxExposureStep"])

    def test_accent_frequency_is_bounded_even_when_local_tempo_is_fast(self):
        input_pulse=np.zeros(120)
        input_pulse[::4]=1
        output=director.bounded_pulse(input_pulse,.05,1.65,.12)
        peaks=np.flatnonzero(output==1)
        self.assertGreater(len(peaks),3)
        self.assertTrue(np.all(np.diff(peaks)*.05 >= 1/1.65))

    def test_lead_only_pitch_guard_and_no_activity_outside_observed_clock(self):
        trajectory=[dict(sample=i*50,pitchHz=440 if i==12 else 220,pitchStrength=.9,relativeLevelDB=-17)
                    for i in range(25)]
        native=dict(lane="lead",rate=1000,trajectory=trajectory)
        enhanced=native_pitch(native,self.structure)
        self.assertLess(max(map(abs,enhanced["vocalPitch"])),.01)
        self.assertEqual(enhanced["vocalActivity"][40],0)
        self.assertIsNone(native_pitch(dict(native,lane="master"),self.structure))


if __name__=="__main__":
    unittest.main()
