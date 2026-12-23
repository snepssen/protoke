import importlib.util
import unittest
import re

import face_render
import performance_evidence as evidence


def fixture():
    channels = dict(
        origin=0.005,
        hop=0.01,
        level=[-14] * 100,
        f0=[300] * 100,
        voicing=[0.8] * 100,
        high=[-35] * 100,
        low=[-12] * 100,
        flatness=[-24] * 100,
        centroid=[950] * 100,
    )
    event = dict(
        start=0.105,
        end=0.805,
        detectionConfidence=0.75,
        articulationOnsets=[0.405],
        unvoiced=[dict(start=0.105, end=0.235)],
    )
    return dict(
        schema="protoke.acoustic-performance/2",
        sampleRate=44100,
        duration=1,
        channels=channels,
        events=[event],
    )


class ProjectionTests(unittest.TestCase):
    def test_sample_clock_and_unlinked_mix(self):
        doc = fixture()
        track = evidence.project(doc, True)
        self.assertEqual(track.times[99], round(0.995 * 44100))
        self.assertEqual(
            track.segments(0, 1), [(round(0.105 * 44100) / 44100, round(0.805 * 44100) / 44100)]
        )
        self.assertTrue(track.noise[11])
        self.assertEqual(track.attack[40], 0.75)
        self.assertEqual(track.release[79], 0.75)
        self.assertFalse(evidence.project(doc, None).segments(0, 1))
        self.assertEqual(track.level_at(-1), 0)
        self.assertEqual(track.classes[0], "unknown")
        self.assertEqual(track.document([], [], [], [])["schema"], evidence.SCHEMA)

    def test_empty_truncated_and_unavailable(self):
        doc = fixture()
        doc["channels"]["high"].pop()
        for data in (None, {}, doc, dict(fixture(), events=[{}])):
            self.assertIsNone(evidence.project(data, None))

    def test_personalisation_and_reduced_motion(self):
        track = evidence.project(fixture(), True)
        for style in ("matrix", "solid"):

            def render(reduced):
                return face_render.build_face_ass(
                    [],
                    1,
                    vocals=track,
                    style=style,
                    reduced=reduced,
                    dials=dict(mouth=dict(skew=0.37)),
                )[0]

            text = render(False)
            self.assertEqual(text, render(False))
            alpha = [int(a, 16) for a in re.findall(r"\\1a&H(..)&", text)]
            self.assertGreater(len(set(alpha)), 1)
            self.assertLessEqual(max(abs(x - y) for x, y in zip(alpha, alpha[1:])), 11)
            safe = render(True)
            self.assertNotIn(r"\1a&H", safe)
            moves = [v.split(",") for v in re.findall(r"\\move\(([^)]+)\)", safe)]
            self.assertTrue(moves)
            self.assertTrue(all(v[:2] == v[2:] == moves[0][:2] for v in moves))

    def test_manual_and_verified_groups(self):
        items = [
            dict(text=k, start=i / 2, end=(i + 1) / 2, source="manual", verified=True)
            for i, k in enumerate(("th", "ow"))
        ]
        w = dict(text="thow", start=0, end=1, supportedGroups=items, sourceWordIDs=["abc"])
        self.assertEqual(evidence.presentation_units(w), (items, "group"))
        self.assertEqual(evidence.presentation_units(dict(w, manual=True)), ([], "word"))
        self.assertEqual(
            evidence.presentation_units(dict(w, supportedGroups=items[:1])), ([], "word")
        )
        rows = [
            evidence.occurrence(dict(w, occurrenceID=k), 44100, i) for i, k in enumerate(("a", "b"))
        ]
        self.assertEqual(rows[0]["references"], rows[1]["references"])
        self.assertNotEqual(rows[0]["id"], rows[1]["id"])
        items[1]["verified"] = False
        self.assertEqual(evidence.presentation_units(w), ([], "word"))

    def test_trimmed_face_motion_uses_absolute_phase(self):
        import lyrics_engine

        cue = r"Dialogue: 0,0:00:01.00,0:00:02.00,Face,,0,0,0,{\move(0,-2,4,2)\frz-4\t(\frz4)}"
        result = lyrics_engine.ass_excerpt(cue, 1.25, 0.5)
        self.assertIn(r"\move(1.000,-1.000,3.000,1.000)\frz-2.000\t(\frz2.000)", result)


class WordlessTests(unittest.TestCase):
    """Vocal events reach the performers without words, and are never named as a vocalisation."""

    def song(self, **channels):
        doc = fixture()
        doc["events"][0].update(unlabelled=True, unvoiced=[], detectionConfidence=0.9)
        doc["channels"].update({k: [v] * 100 if not isinstance(v, list) else v for k, v in channels.items()})
        return doc

    # What is measured, not what it is called: hum, whistle or eep, breath, slide or yodel.
    KINDS = {
        "low resonance": dict(centroid=300, high=-60),
        "narrow tone": dict(f0=[1500] * 100, centroid=1520, flatness=-35),
        "frication": dict(f0=0, voicing=0, high=-10),
        "voiced": dict(f0=[220 + 4 * i for i in range(100)]),
    }

    def test_each_kind_of_sound_moves_the_face_without_words(self):
        shapes = {}
        for tag, channels in self.KINDS.items():
            with self.subTest(tag):
                track = evidence.project(self.song(**channels), True)
                self.assertEqual(track.classes[50], tag)
                self.assertTrue(track.segments(0, 1))
                poses = self.poses(track)
                self.assertGreater(poses[36].activity, poses[3].activity)
                shapes[tag] = (round(poses[36].mouth.width, 3), round(poses[36].mouth.aperture, 3))
        self.assertEqual(len(set(shapes.values())), len(self.KINDS), "different sounds look different")

    def poses(self, track):
        import face_performance
        import face_presets
        resting = face_presets.resolve({}, "For posting")
        return face_performance.Performance(resting, [], 1, {"visorProfile": "performer"}, face_performance.Cues(track)).poses

    def test_retriggers_and_unknown_events_are_kept_and_unnamed(self):
        doc = self.song()
        doc["events"][0]["articulationOnsets"] = [0.255, 0.405, 0.555]
        track = evidence.project(doc, True)
        self.assertEqual(sum(value > 0 for value in track.attack), 4)
        document = track.document([], [], [], [])
        self.assertEqual(document["observations"]["events"], doc["events"])
        self.assertEqual(document["performed"], [])
        self.assertLessEqual(set(document["frames"]["articulation"]),
                             {"unknown", "voiced", "unvoiced", "frication", "narrow tone", "low resonance"})

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_the_director_receives_wordless_vocal_activity_and_pitch(self):
        import director_inputs
        channels = dict(energy=[0.4] * 200, bass=[0.2] * 200, drums=[0.2] * 200, vocalActivity=[0.8] * 200,
                        unlabelledVocal=[1.0] * 200, vocalPitch=[0.3] * 200)
        inputs = director_inputs.Inputs.from_analysis(
            dict(channels=channels, methods={}, grid=0.05, duration=10, provenance=dict(acoustic=True)), [])
        self.assertTrue(inputs.acoustic)
        self.assertEqual(inputs.phrases, ())
        self.assertEqual(inputs.structure["channels"]["unlabelledVocal"], [1.0] * 200)
        self.assertEqual(inputs.structure["channels"]["vocalPitch"], [0.3] * 200)
