"""Composition discipline and timing invariants for the E27 stage."""
from pathlib import Path
import importlib.util
import re
import tempfile
import unittest

import app
import director
import lyrics_engine
import render_composition


ART = {"source":{"width":1672,"height":941},
       "protection":{"plate":"source.png","text":[[[.06,.1],[.45,.1],[.45,.3],[.06,.3]]]}}


class CompositionTests(unittest.TestCase):
    def stage(self, mode, art=ART, width=1920, height=1080, **extra):
        settings=app.normalise_settings({**app.DEFAULTS,"compositionMode":mode,**extra})
        return director.composition_layout(settings,art,[{"text":"breathe"}],width,height,has_artwork=bool(art))

    def test_artwork_fills_matching_canvas_even_when_face_is_selected(self):
        layout=self.stage("artwork",face=True)
        self.assertIsNone(layout["visor"])
        self.assertGreaterEqual(layout["artFrame"][2],1)
        self.assertGreaterEqual(layout["artFrame"][3],1)
        self.assertEqual(layout["lineCount"],2)

    def test_automatic_fit_preserves_landscape_art_in_portrait_with_cover_override(self):
        fit=self.stage("artwork",width=1080,height=1920)
        cover=self.stage("artwork",width=1080,height=1920,artworkFraming="cover")
        self.assertEqual(fit["framing"],"fit")
        self.assertEqual(fit["artFrame"][2],1)
        self.assertLess(fit["artFrame"][3],.5)
        self.assertEqual(cover["artFrame"][3],1)
        self.assertGreater(cover["artFrame"][2],2)

    def test_hybrid_never_shrinks_art_and_explicit_character_off_works(self):
        art=self.stage("artwork")
        left=self.stage("hybrid",compositionSide="left")
        right=self.stage("hybrid",compositionSide="right")
        self.assertEqual(art["artFrame"],left["artFrame"])
        self.assertEqual(left["artFrame"],right["artFrame"])
        self.assertLess(left["visor"][0],right["visor"][0])
        self.assertIsNone(self.stage("hybrid",compositionFace=False)["visor"])

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_protogen_on_black_uses_no_art_or_panel(self):
        layout=self.stage("protogen")
        self.assertIsNone(layout["artFrame"])
        self.assertGreater(layout["visor"][2],.5)
        direction={"plan":director.static_plan(layout),"structure":{},"cache":None}
        recipe=render_composition.recipe({"width":1920,"height":1080},5,"cover.png","lyrics.ass",
                                         "visor.visor.json",direction=direction)
        self.assertEqual([x["kind"] for x in recipe["layers"]],["solid","visor","text"])
        self.assertEqual(recipe["layers"][0]["color"],[0,0,0,1])

    def test_still_appearance_does_not_prepare_musical_or_acoustic_evidence(self):
        settings=app.normalise_settings({**app.DEFAULTS,"compositionMode":"protogen"})
        prepared={"folder":"local","audio":"unread.wav","defaultCover":True}
        from unittest.mock import patch
        with patch.object(app,"prepare_evidence") as evidence:
            direction=app.direction_for({"log":[]},prepared,settings)
            self.assertTrue(direction["plan"]["still"])
            evidence.assert_not_called()

    def test_line_budget_and_shaping_input_remain_stable(self):
        words=[dict(text=text,start=i*.13,end=(i+1)*.13,manual=True)
               for i,text in enumerate(("é e\u0301 français Straße fi ffi 日本語 Magyar ångström").split()*4)]
        before=[w.copy() for w in words]
        with tempfile.TemporaryDirectory() as folder:
            for count in (1,2,4):
                layout=self.stage("artwork",lineCount=count)
                out=Path(folder)/"words.ass"
                lyrics_engine.transcript_to_ass(None,out,{},timeline=(words,None),region=layout["lyrics"],
                                                line_count=count,karaoke=True)
                positions=set(re.findall(r"\\pos\(\d+,(\d+)\)",out.read_text(encoding="utf-8")))
                # Final short page may have a different position. Every
                # simultaneous interval still respects the selected budget.
                cues={}
                for row in out.read_text(encoding="utf-8").splitlines():
                    if row.startswith("Dialogue:"):
                        _,a,b,*_=row.split(",")
                        cues[a,b]=cues.get((a,b),0)+1
                self.assertEqual(max(cues.values()),count)
                self.assertGreaterEqual(len(positions),count)
                self.assertIn("e\u0301",out.read_text(encoding="utf-8"))
        self.assertEqual(words,before)
