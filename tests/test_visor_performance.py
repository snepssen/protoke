import json
import math
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import face_performance
import face_presets
import face_render
import face_visemes
import face_visor
import face_matrix


class Cues:
    rate = 44100

    def __init__(self, value):
        self.value = value

    def at(self,time):
        return self.value(time)


def vocal(t, energy=.8, pitch=200, activity=True, level=.7, on=0., fric=0., tag="voiced"):
    return level,activity,on,0.,.9,pitch,fric,tag,energy,0.


class VisorTests(unittest.TestCase):
    def setUp(self):
        self.dials = face_presets.from_expression(face_presets.face_expression.DEFAULT_EXPRESSION)
        self.dials["mouth"].update(skew=.42,curve=.62,jag=.42,aperture=0.)
        self.face = face_presets.to_face(self.dials)
        self.settings = dict(faceDials=self.dials,faceStyle="matrix",
                             faceVisor="curved",visorPerformance="performer")

    def test_explicit_idle_keys_use_custom_pose_on_every_kind_of_gap(self):
        words = [dict(text="oh",start=a,end=a+.22) for a in (1,1.9,6)]
        keys = face_visemes.mouth_keyframes(words,resting_mouth=self.face.mouth)
        for t in (0,1.48,2.4,5,7):
            self.assertEqual(face_visemes.mouth_at(keys,t)[0].values(),self.face.mouth.values())

    def test_preset_name_only_old_projects_resolve_saved_dials(self):
        with tempfile.TemporaryDirectory() as d:
            with patch.object(face_presets,"presets_path",return_value=str(Path(d)/"presets.json")):
                face_presets.save("For a test",self.dials)
                resolved = face_presets.resolve(None,"For a test")
                self.assertEqual(resolved.mouth.values(),self.face.mouth.values())

    def test_rest_mask_exact_and_reopens_at_clock(self):
        cues = Cues(lambda t:vocal(t,activity=1<t<1.6,pitch=210 if 1<t<1.6 else 0))
        settings = self.settings | {"visorControls":{"eyes":0}}
        a = face_performance.Performance(self.face,[],3,settings,cues)
        b = face_performance.Performance(self.face,[],3,json.loads(json.dumps(settings)),cues)
        x,y = (face_visor.compile_track(p,settings) for p in (a,b))
        self.assertEqual(x,y)
        self.assertEqual(a.pose_at(2.8).mouth.values(),self.face.mouth.values())
        self.assertEqual(x["frames"][0][-1],x["frames"][-1][-1])
        self.assertNotEqual(x["frames"][0][-1],x["frames"][60][-1])

    def test_pitch_and_level_do_not_reset_the_mouth(self):
        def run(level):
            cues = Cues(lambda t:vocal(t,pitch=420+150*math.sin(48*t),level=level))
            return face_performance.Performance(self.face,[],2,self.settings,cues)
        quiet,loud = run(.11),run(.99)
        a,b = quiet.poses[24:],loud.poses[24:]
        self.assertEqual([p.mouth.values() for p in a],[p.mouth.values() for p in b])
        self.assertTrue(all(p.cue=="continuous resonance" for p in b))
        self.assertGreater(b[-1].lighting[0],a[-1].lighting[0])
        self.assertLess(max(p.mouth.aperture for p in b)-min(p.mouth.aperture for p in b),.07)

    def test_instrumental_movement_and_seed_variation_leave_lyrics_alone(self):
        cues = Cues(lambda t:vocal(t,pitch=0,activity=False,level=0))
        a = face_performance.Performance(self.face,[],4,self.settings,cues)
        b = face_performance.Performance(self.face,[],4,self.settings|{"visorSeed":8},cues)
        self.assertTrue(all(p.mouth is self.face.mouth or p.mouth.values()==self.face.mouth.values() for p in a.poses))
        self.assertGreater(max(abs(p.position[0]) for p in a.poses),.005)
        self.assertNotEqual(a.poses[60].angles,b.poses[60].angles)
        r = face_performance.Performance(self.face,[],4,self.settings|{"visorControls":{"reduceMotion":True}},cues)
        self.assertLess(max(abs(p.position[0]) for p in r.poses),max(abs(p.position[0]) for p in a.poses)*.3)

    def test_qualified_anchor_refines_only_automatic_internal_timing(self):
        q = dict(text="mat",start=1.,end=1.5)
        baseline = face_performance.articulation([q])
        target = baseline[0][1]+.025
        projection = dict(masterRate=48000,words=[dict(text="mat",startSample=48000,endSample=72000,
            presentation={"adaptive":[{"startSample":48000},{"startSample":round(target*48000)}]})])
        refined = face_performance.articulation([q],projection)
        self.assertAlmostEqual(refined[0][1],target,places=4)
        self.assertEqual([baseline[0][0],baseline[-1][1]],[refined[0][0],refined[-1][1]])
        locked = face_performance.articulation([dict(q,manual=True)],projection)
        self.assertEqual([x[:3] for x in locked],[x[:3] for x in baseline])
        # Newer sound timing lists finer cuts for the mouth than for the lyrics.
        finer = projection | {"schema":"protoke.word-sounds.projection/2"}
        self.assertEqual(face_performance.articulation([q],finer),refined)
        finer["words"] = [projection["words"][0] | {"presentation":{"sound":projection["words"][0]["presentation"]["adaptive"]}}]
        self.assertEqual(face_performance.articulation([q],finer),refined)


if __name__ == "__main__":
    unittest.main()
