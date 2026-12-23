import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


TOOL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL))

import app  # noqa: E402
import lyrics_align  # noqa: E402
import lyrics_engine  # noqa: E402
import track_assets  # noqa: E402
import video_effects  # noqa: E402
import video_formats  # noqa: E402


class LyricsEngineTests(unittest.TestCase):
    def test_instrumental_track_produces_an_empty_subtitle_track(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            source = path / "instrumental.json"
            target = path / "instrumental.ass"
            source.write_text("[]", encoding="utf-8")
            words, lines, _ = lyrics_engine.transcript_to_ass(
                source, target, {}, smart=True)
            self.assertEqual((words, lines), (0, 0))
            self.assertIn("[Events]", target.read_text(encoding="utf-8"))
            self.assertNotIn("Dialogue:", target.read_text(encoding="utf-8"))

    def test_loads_and_sorts_supported_word_list(self):
        data = [
            {"timestamp": "00:02.000-00:03.000", "text": "second"},
            {"timestamp": "00:00.500-00:01.000", "text": "first"},
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "words.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            words = lyrics_engine.load_words(path)
        self.assertEqual([word["text"] for word in words], ["first", "second"])
        self.assertEqual(words[0]["start"], 0.5)

    def test_ass_escapes_control_characters(self):
        lines = [{
            "start": 0.0,
            "end": 1.0,
            "text": r"a{b}\\c",
            "words": [{"text": r"a{b}\\c", "start": 0.0, "end": 1.0}],
        }]
        ass = lyrics_engine.build_ass(
            lines,
            {"accent": "#FFD400", "active": "#FFFFFF", "inactive": "#8A99A8"},
        )
        self.assertIn("a(b)//c", ass)
        self.assertNotIn(r"a{b}", ass)

    def test_portrait_ass_uses_portrait_canvas_and_centres_lyrics(self):
        data = [
            {"start": 0.0, "end": 0.4, "text": "hello"},
            {"start": 0.4, "end": 0.9, "text": "portrait"},
        ]
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "words.json"
            target = Path(directory) / "words.ass"
            source.write_text(json.dumps(data), encoding="utf-8")
            lyrics_engine.transcript_to_ass(
                source, target,
                {"accent": "#FFD400", "active": "#FFFFFF",
                 "inactive": "#8A99A8"},
                video_format="portrait",
            )
            ass = target.read_text(encoding="utf-8")
        self.assertIn("PlayResX: 1080", ass)
        self.assertIn("PlayResY: 1920", ass)
        self.assertIn(r"\pos(540,", ass)

    def test_reading_page_keeps_up_to_five_lines_visible(self):
        lines = []
        for index, word in enumerate(("one", "two", "three", "four")):
            start = index * 0.25
            lines.append({
                "start": start, "end": start + 0.25, "text": word,
                "words": [{"text": word, "start": start,
                           "end": start + 0.25}],
            })
        ass = lyrics_engine.build_ass(
            lines,
            {"accent": "#FFD400", "active": "#FFFFFF",
             "inactive": "#8A99A8"},
        )
        first_window = [line for line in ass.splitlines()
                        if ",0:00:00.00,0:00:00.25," in line]
        self.assertEqual(len(first_window), 4)
        self.assertTrue(any("one" in line for line in first_window))
        self.assertTrue(any("two" in line for line in first_window))
        self.assertTrue(any("three" in line for line in first_window))
        self.assertTrue(any("four" in line for line in first_window))

    def test_line_count_limits_each_reading_page(self):
        lines = [{
            "start": index, "end": index + 1, "text": word,
            "words": [{"text": word, "start": index, "end": index + 1}],
        } for index, word in enumerate(("one", "two", "three", "four"))]
        ass = lyrics_engine.build_ass(
            lines,
            {"accent": "#FFD400", "active": "#FFFFFF",
             "inactive": "#8A99A8"},
            lines_per_page=2,
        )
        first_window = [line for line in ass.splitlines()
                        if ",0:00:00.00,0:00:01.00," in line]
        self.assertEqual(len(first_window), 2)
        self.assertFalse(any("three" in line for line in first_window))

    def test_random_active_colour_stays_on_each_line_and_keeps_accent(self):
        lines = []
        for index in range(2):
            start = float(index)
            lines.append({"start": start, "end": start + 1, "words": [
                {"text": "first", "start": start, "end": start + 0.5},
                {"text": "second", "start": start + 0.5, "end": start + 1},
            ]})
        ass = lyrics_engine.build_ass(
            lines, {"accent": "#FF0000", "active_choices": ["#00FF00", "#0000FF"]})
        active = [event.split(")}", 1)[1] for event in ass.splitlines()
                  if event.startswith("Dialogue:") and ",Active," in event]
        colours = [event.split("}", 1)[0] for event in active[:4]]
        self.assertEqual(colours[0], colours[1])
        self.assertEqual(colours[2], colours[3])
        self.assertNotEqual(colours[0], colours[2])
        self.assertTrue(all(r"\c&H0000FF&" in event for event in active[:4]))

    def test_centre_position_straddles_canvas_midpoint(self):
        lines = [{
            "start": index, "end": index + 1, "text": word,
            "words": [{"text": word, "start": index, "end": index + 1}],
        } for index, word in enumerate(("one", "two", "three"))]
        ass = lyrics_engine.build_ass(
            lines,
            {"accent": "#FFD400", "active": "#FFFFFF",
             "inactive": "#8A99A8"},
            gap=100, lyric_position="center",
        )
        self.assertIn(r"\pos(960,440)", ass)
        self.assertIn(r"\pos(960,540)", ass)
        self.assertIn(r"\pos(960,640)", ass)

    def test_wrap_line_rebalances_a_short_orphan(self):
        words = [{"text": word, "start": index, "end": index + 0.5}
                 for index, word in enumerate(
                     ("one", "two", "three", "four", "five", "six"))]
        chunks = lyrics_engine.wrap_line(words, max_chars=100, max_words=5)
        self.assertEqual([len(chunk) for chunk in chunks], [3, 3])


class VideoFormatTests(unittest.TestCase):
    def test_portrait_output_does_not_overwrite_landscape(self):
        self.assertEqual(video_formats.output_name("song.wav", "landscape"),
                         "song.mp4")
        self.assertEqual(video_formats.output_name("song.wav", "portrait"),
                         "song-short.mp4")

    def test_unknown_format_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "Unknown video format"):
            video_formats.get_video_format("square")


class VideoEffectsTests(unittest.TestCase):
    def test_hue_and_edge_lighting_can_be_rendered_independently(self):
        controls = app.motion_controls({"frame": False, "hue": False, "lights": True,
                                       "lightsStrength": .4, "lightsSpeed": .7})
        settings = {"visualMode": "party", "waveform": "off", "motionControls": controls}
        graph, _ = video_effects.build_filter_graph(
            {"width": 640, "height": 360}, "lyrics.ass", settings, party_commands="party.cmd")
        energy = [(i / 80, 1.0) for i in range(80)]
        script = video_effects.party_command_script(energy, [0.0, .5], controls=controls)
        self.assertIn("blend@lights", graph)
        self.assertIn("blend@lights all_opacity 0.400", script)
        self.assertNotIn("hue@party", graph + script)

        controls.update(lights=False, hue=True, hueSpeed=2, hueStrength=.35)
        graph, _ = video_effects.build_filter_graph(
            {"width": 640, "height": 360}, "lyrics.ass", settings, party_commands="party.cmd")
        script = video_effects.party_command_script(energy, [0.0, .5], controls=controls)
        self.assertNotIn("blend@lights", graph + script)
        self.assertIn("all_opacity=0.350", graph)
        self.assertIn("hue@party h 114.000", script)

    def test_ambient_bottom_waveform_builds_mapped_filter_graph(self):
        graph, audio_map = video_effects.build_filter_graph(
            video_formats.VIDEO_FORMATS["landscape"], "words.ass",
            {"visualMode": "ambient", "waveform": "bottom",
             "accent": "#FFD400"},
        )
        self.assertIn("zoompan=", graph)
        self.assertIn("showfreqs=s=1920x", graph)
        self.assertIn("subtitles=words.ass[video]", graph)
        self.assertEqual(audio_map, "[audioout]")

    def test_party_mode_blends_the_treatment_and_keeps_the_side_waveform(self):
        graph, _ = video_effects.build_filter_graph(
            video_formats.VIDEO_FORMATS["portrait"], "words.ass",
            {"visualMode": "party", "waveform": "side",
             "accent": "#12ABEF"}, party_commands="party.cmd",
        )
        self.assertIn("sendcmd=f=party.cmd", graph)
        self.assertIn("[wet][clean]blend@party", graph)
        self.assertIn("showfreqs=s=1920x", graph)
        self.assertIn("transpose=1", graph)

    def test_extreme_party_adds_strobe_and_audio_reactive_shader(self):
        graph, audio_map = video_effects.build_filter_graph(
            video_formats.VIDEO_FORMATS["landscape"], "words.ass",
            {"visualMode": "party", "extremeMode": True,
             "waveform": "bottom", "accent": "#FFD400"}, party_commands="party.cmd",
        )
        self.assertIn("rgbashift=", graph)
        self.assertIn("eq@flash=brightness=-0.035", graph)
        self.assertIn("asplit=3", graph)
        self.assertIn("showspectrum=", graph)
        self.assertIn("all_mode=screen", graph)
        self.assertEqual(audio_map, "[audioout]")

    def test_ui_names_character_capacity_and_warns_about_strobe(self):
        html = (TOOL / "index.html").read_text(encoding="utf-8")
        self.assertIn("Characters per line", html)
        self.assertIn("Extreme strobe · seizure risk", html)
        self.assertIn("Photosensitivity warning required", html)

    def test_estimates_synthetic_120_bpm_pulse(self):
        sample_rate = 400
        samples = [0.0] * (sample_rate * 12)
        for index in range(0, len(samples), sample_rate // 2):
            for offset in range(8):
                samples[index + offset] = 1.0
        bpm = video_effects.estimate_bpm_from_samples(samples, sample_rate)
        self.assertIsNotNone(bpm)
        self.assertLessEqual(abs(bpm - 120), 2)

    def test_party_fades_through_silence_and_follows_local_beats(self):
        rate = video_effects.PARTY_SAMPLE_RATE
        samples = [0.0] * (rate * 20)
        expected = [2.24 + i * 0.5 for i in range(10)]
        expected += [10.37 + i * 0.8 for i in range(10)]
        for beat in expected:
            start = round(beat * rate)
            for index in range(round(0.055 * rate)):
                samples[start + index] = 0.8 * math.sin(math.tau * 120 * index / rate)
        levels, beats = video_effects.party_timeline(samples, rate)
        self.assertEqual(len(beats), len(expected))
        for measured, actual in zip(beats, expected):
            self.assertAlmostEqual(measured, actual, delta=0.025)
        self.assertEqual(levels[80][1], 0)
        self.assertEqual(levels[9 * 80][1], 0)
        self.assertGreater(levels[4 * 80][1], levels[13 * 80][1])
        script = video_effects.party_command_script(levels, beats, extreme=True)
        flashes = [float(line.split()[0]) for line in script.splitlines()
                   if "brightness 0.20" in line]
        self.assertGreater(len(flashes), 0)
        self.assertTrue(all(min(abs(time - beat) for beat in expected) < 0.025
                            for time in flashes))
        _, fixed = video_effects.party_timeline(samples, rate, manual_bpm=120)
        self.assertEqual(fixed, beats[:10])


class LyricsAlignmentTests(unittest.TestCase):
    def test_missed_line_stays_visible_until_the_next_timed_word(self):
        trans = [
            {"text": "before", "start": 1.0, "end": 2.0},
            {"text": "noise", "start": 4.0, "end": 4.1},
            {"text": "after", "start": 8.0, "end": 9.0},
        ]
        lines, stats = lyrics_align.align_words(
            trans, ["before", "Rat a tat boom", "after"])
        self.assertEqual(stats["matched"], 2)
        self.assertEqual(lines[0], trans[:1])
        self.assertEqual(lines[2], trans[2:])
        self.assertTrue(all(not w["timing_reliable"] for w in lines[1]))
        ass = lyrics_engine.build_ass(
            [{"words": line, "start": line[0]["start"],
              "end": line[-1]["end"]} for line in lines],
            {"accent": "#FFD400"})
        fallback = [event for event in ass.splitlines()
                    if ",0:00:02.00,0:00:08.00,Active," in event]
        self.assertEqual(len(fallback), 1)
        self.assertTrue(fallback[0].endswith("Rat a tat boom"))
        self.assertIn(",0:00:08.00,0:00:09.00,Active,", ass)
        self.assertIn(r"&}after{\c", ass)

    def test_rtf_conversion_discards_font_table(self):
        rtf = r"{\rtf1{\fonttbl{\f0 Helvetica;}}Hello\par world}"
        self.assertEqual(lyrics_align.rtf_to_text(rtf).strip(), "Hello\nworld")

    def test_rtf_unicode_keeps_neither_its_codes_nor_its_substitutes(self):
        # TextEdit, then Word: \\uc0 names no substitute, otherwise one follows each character.
        self.assertEqual(lyrics_align.rtf_to_text(r"{\rtf1 it\uc0\u8217 s \u-10179 \u-8704 }"), "it’s \U0001F600")
        self.assertEqual(lyrics_align.rtf_to_text(r"{\rtf1 it\u8217?s {\uc2 \u233\'e9xt} \u322l}"), "it’s ét ł")

    def test_a_companion_rtf_is_read_as_text(self):
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "Song.rtf")
            Path(path).write_text(r"{\rtf1 Song\par [Verse]\par It\uc0\u8217 s here\par}")
            self.assertEqual(track_assets.parse_track_lyrics(path), {"title": "Song", "lines": ["It's here"]})

    def test_title_match_ignores_track_number_and_punctuation(self):
        tracks = {"shadow at the gates": {"title": "Shadow At The Gates", "lines": ["x"]}}
        match = lyrics_align.match_track(tracks, "/music/04 - Shadow at the Gates.wav")
        self.assertEqual(match["title"], "Shadow At The Gates")


if __name__ == "__main__":
    unittest.main()
