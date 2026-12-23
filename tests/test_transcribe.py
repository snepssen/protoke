"""The transcription seam and the cross-platform support layer."""

import importlib.util
import array
import importlib.metadata
from pathlib import Path
import os
import sys
import tempfile
import time
import types
import unittest
from unittest import mock


TOOL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL))

import platform_support  # noqa: E402
import transcribe  # noqa: E402
from transcribe import base  # noqa: E402
from transcribe import mlx_parakeet, native, onnx_parakeet  # noqa: E402


class ProbeTests(unittest.TestCase):
    def test_probe_describes_every_engine(self):
        described = transcribe.probe()
        self.assertEqual(len(described), len(transcribe.ENGINES))
        for entry in described:
            for key in ("name", "label", "detail", "available", "reason",
                        "installHint"):
                self.assertIn(key, entry)

    def test_probe_is_ordered_by_preference(self):
        with mock.patch.object(transcribe.MlxParakeetEngine, "needs_download", return_value=False):
            names = [entry["name"] for entry in transcribe.probe()]
        priorities = [next(engine.priority for engine in transcribe.ENGINES
                           if engine.name == name) for name in names]
        self.assertEqual(priorities, sorted(priorities))

    def test_weights_already_here_come_before_a_download(self):
        mlx, onnx = transcribe.MlxParakeetEngine, transcribe.OnnxParakeetEngine
        for wanted, missing, ready in (("onnx-parakeet", (True, False), True), ("mlx-parakeet", (True, True), True),
                                       ("mlx-parakeet", (False, False), True), ("mlx-parakeet", (True, False), False)):
            with self.subTest(missing=missing, ready=ready), \
                    mock.patch.object(mlx, "needs_download", return_value=missing[0]), \
                    mock.patch.object(onnx, "needs_download", return_value=missing[1]), \
                    mock.patch.object(mlx, "availability", return_value=(True, "")), \
                    mock.patch.object(onnx, "availability", return_value=(ready, "")):
                self.assertEqual(transcribe.candidates()[0], wanted)

    def test_unavailable_engines_explain_themselves(self):
        for entry in transcribe.probe():
            if not entry["available"]:
                self.assertTrue(entry["reason"])
                self.assertTrue(entry["installHint"])

    def test_unknown_engine_is_rejected(self):
        with self.assertRaises(transcribe.EngineUnavailable):
            transcribe.resolve("nonexistent-engine")

    def test_every_engine_accepts_the_shared_options(self):
        # create() hands one option bag to whichever engine it builds, so an
        # engine that refuses an unknown keyword breaks every other one.
        import inspect

        for engine in transcribe.ENGINES:
            parameters = inspect.signature(engine.__init__).parameters
            self.assertTrue(
                any(item.kind is item.VAR_KEYWORD
                    for item in parameters.values()),
                f"{engine.name} must accept **kwargs")

    def test_install_summary_names_the_portable_engine(self):
        self.assertIn("onnx-asr", transcribe.install_summary())


class WordHandlingTests(unittest.TestCase):
    def test_subword_tokens_merge_into_words(self):
        words = base.merge_subword_tokens(
            [" hel", "lo", " world"], [0.0, 0.2, 0.5], audio_end=0.9)
        self.assertEqual([word["text"] for word in words], ["hello", "world"])
        self.assertAlmostEqual(words[0]["start"], 0.0)
        self.assertAlmostEqual(words[0]["end"], 0.5)
        self.assertAlmostEqual(words[1]["end"], 0.9)

    def test_raw_sentencepiece_marker_is_also_a_word_start(self):
        words = base.merge_subword_tokens(["▁one", "▁two"], [1.0, 1.4])
        self.assertEqual([word["text"] for word in words], ["one", "two"])

    def test_normalise_drops_blanks_sorts_and_orders_bounds(self):
        words = base.normalise_words([
            {"text": "second", "start": 2.0, "end": 2.5},
            {"text": "   ", "start": 0.0, "end": 1.0},
            {"text": "first", "start": 1.0, "end": 0.5},
        ])
        self.assertEqual([word["text"] for word in words],
                         ["first", "second"])
        self.assertLess(words[0]["start"], words[0]["end"])

    def test_payload_parser_accepts_each_documented_shape(self):
        stamped = base.words_from_payload(
            [{"timestamp": "00:01.500-00:02.000", "text": "hi"}])
        segmented = base.words_from_payload(
            {"segments": [{"words": [{"word": "hi", "start": 1.5,
                                      "end": 2.0}]}]})
        plain = base.words_from_payload(
            [{"text": "hi", "start": 1.5, "end": 2.0}])
        self.assertEqual(stamped, segmented)
        self.assertEqual(stamped, plain)

    def test_payload_parser_rejects_an_unknown_shape(self):
        with self.assertRaises(ValueError):
            base.words_from_payload("not a transcript")

    def test_hour_length_timestamps_parse(self):
        self.assertAlmostEqual(base.parse_clock("01:02:03.500"), 3723.5)

    def test_existing_transcript_prefers_the_words_file(self):
        with tempfile.TemporaryDirectory() as folder:
            audio = Path(folder) / "song.wav"
            audio.write_bytes(b"")
            self.assertIsNone(base.existing_transcript(str(audio)))
            (Path(folder) / "song.json").write_text("[]")
            self.assertTrue(
                base.existing_transcript(str(audio)).endswith("song.json"))
            (Path(folder) / "song.words.json").write_text("[]")
            self.assertTrue(base.existing_transcript(str(audio))
                            .endswith("song.words.json"))


class AudioChunkTests(unittest.TestCase):
    def samples(self, seconds, sample_rate=16000, quiet_at=None):
        import array
        import math

        data = array.array("f", [0.0] * (seconds * sample_rate))
        for index in range(len(data)):
            second = index / sample_rate
            quiet = quiet_at and quiet_at[0] < second < quiet_at[1]
            data[index] = 0.0 if quiet else 0.5 * math.sin(index * 0.01)
        return data

    def test_short_audio_is_left_whole(self):
        from transcribe import audio

        self.assertEqual(audio.split_points(self.samples(60)), [])

    def test_long_audio_is_cut_where_it_is_quiet(self):
        from transcribe import audio

        data = self.samples(300, quiet_at=(119, 121))
        cuts = audio.split_points(data)
        self.assertTrue(cuts)
        self.assertAlmostEqual(cuts[0] / 16000, 120, delta=1.5)

    def test_chunks_cover_the_track_without_gaps(self):
        from transcribe import audio

        data = self.samples(300, quiet_at=(119, 121))
        pieces = list(audio.chunks(data))
        self.assertGreater(len(pieces), 1)
        total = sum(len(chunk) for _, chunk in pieces)
        self.assertEqual(total, len(data))
        expected = 0.0
        for offset, chunk in pieces:
            self.assertAlmostEqual(offset, expected, places=5)
            expected += len(chunk) / 16000


class OnnxParakeetTests(unittest.TestCase):
    def engine(self, **options):
        with mock.patch.object(onnx_parakeet.OnnxParakeetEngine,
                               "availability", return_value=(True, "")):
            return onnx_parakeet.OnnxParakeetEngine(
                ffmpeg="ffmpeg", **options)

    def test_default_model_preserves_full_precision_timing(self):
        engine = self.engine()
        self.assertIsNone(engine.quantization)

    def test_macos_avoids_coreml_for_the_large_onnx_graph(self):
        with mock.patch.object(onnx_parakeet.sys, "platform", "darwin"):
            engine = self.engine()
        self.assertEqual(engine.providers, ("CPUExecutionProvider",))

    def test_explicit_provider_is_preserved(self):
        engine = self.engine(providers=("CUDAExecutionProvider",))
        self.assertEqual(engine.providers, ("CUDAExecutionProvider",))

    def test_load_passes_the_memory_safe_options_to_onnx_asr(self):
        adapter = mock.Mock()
        timestamped = mock.Mock()
        adapter.with_timestamps.return_value = timestamped
        fake_module = types.SimpleNamespace(load_model=mock.Mock(
            return_value=adapter))
        with mock.patch.object(onnx_parakeet.sys, "platform", "darwin"), \
                mock.patch.dict(sys.modules, {"onnx_asr": fake_module}), \
                mock.patch.object(onnx_parakeet.hub.model_store, "available", return_value=False), \
                mock.patch.object(onnx_parakeet, "_complete", return_value=False), \
                mock.patch.object(onnx_parakeet.hub, "pinned_snapshot",
                                  return_value="/pinned"):
            engine = self.engine()
            self.assertIs(engine._load(), timestamped)
        fake_module.load_model.assert_called_once_with(
            onnx_parakeet.DEFAULT_MODEL,
            path="/pinned",
            quantization=None,
            providers=("CPUExecutionProvider",))


class RememberedTests(unittest.TestCase):
    def test_every_parakeet_counts_also_without_its_model(self):
        both = ["mlx-parakeet", "onnx-parakeet"]
        for names, expected in ((["macwhisper"], [*both, "macwhisper"]), (["onnx-parakeet"], both[::-1]), (both, both)):
            with self.subTest(names=names), mock.patch.object(transcribe, "candidates", return_value=names):
                self.assertEqual(transcribe.remembered(), expected)
        with mock.patch.object(transcribe, "candidates", side_effect=transcribe.EngineUnavailable("none")):
            self.assertEqual(transcribe.remembered(), both)
        self.assertEqual(transcribe.remembered("macwhisper"), ["macwhisper"])

    def test_the_python_engine_loads_protokes_own_copy(self):
        engine = onnx_parakeet.OnnxParakeetEngine.__new__(onnx_parakeet.OnnxParakeetEngine)
        engine.model_name, engine.quantization, engine._model = onnx_parakeet.DEFAULT_MODEL, None, None
        engine.model_path = engine.providers = None
        module = types.SimpleNamespace(load_model=mock.Mock())
        with mock.patch.dict(sys.modules, {"onnx_asr": module}), \
                mock.patch.object(onnx_parakeet.hub.model_store, "available", return_value=False), \
                mock.patch.object(onnx_parakeet, "_complete", side_effect=lambda folder, repo=None: "parakeet-onnx" in folder), \
                mock.patch.object(onnx_parakeet.hub, "pinned_snapshot") as download:
            engine._load()
        self.assertIn("parakeet-onnx", module.load_model.call_args.kwargs["path"])
        download.assert_not_called()


@unittest.skipUnless(os.name == "posix", "uses a shell script")
class NativeParakeetTests(unittest.TestCase):
    """The app's recogniser, stood in for by a small script."""

    ANSWER = '{"runtime": "1", "words": [{"text": "hi", "start": 0.08, "end": 0.4}]}'

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / "MacOS").mkdir()
        (self.root / "Frameworks").mkdir()
        self.tool = self.root / "MacOS" / "protoke"
        self.script(f"echo 'progress:0.5 Halfway' >&2\necho '{self.ANSWER}'")
        (self.root / "Frameworks" / "libonnxruntime.dylib").write_bytes(b"x")
        environment = mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": str(self.tool)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("PROTOKE_ONNX_LIBRARY", None)
        decode = mock.patch.object(onnx_parakeet.audio_io, "decode_mono", return_value=array.array("f", [0.] * 16000))
        decode.start()
        self.addCleanup(decode.stop)

    def script(self, body):
        self.tool.write_text(f"#!/bin/sh\n{body}\n")
        self.tool.chmod(0o755)

    def engine(self, **options):
        with mock.patch.object(onnx_parakeet, "_complete", return_value=True):
            return onnx_parakeet.OnnxParakeetEngine(ffmpeg="ffmpeg", model_path="/weights", **options)

    def test_bundled_tool_needs_no_python_packages(self):
        with mock.patch.object(onnx_parakeet.importlib.util, "find_spec", return_value=None):
            engine, seen = self.engine(), []
            self.assertEqual(engine.transcribe("song.wav", lambda *step: seen.append(step)),
                             [{"text": "hi", "start": 0.08, "end": 0.4}])
        self.assertIn((0.5, "Halfway"), seen)

    def test_missing_library_or_weights_leaves_the_python_engine(self):
        with mock.patch.object(onnx_parakeet.importlib.util, "find_spec", return_value=None):
            with mock.patch.object(onnx_parakeet, "_complete", return_value=False):
                self.assertFalse(onnx_parakeet.OnnxParakeetEngine.availability()[0])
            (self.root / "Frameworks" / "libonnxruntime.dylib").unlink()
            with mock.patch.object(onnx_parakeet, "_complete", return_value=True):
                self.assertFalse(onnx_parakeet.OnnxParakeetEngine.availability()[0])

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_failure_uses_the_python_engine_or_explains(self):
        python = mock.Mock()
        python.recognize.return_value = types.SimpleNamespace(tokens=[" hi"], timestamps=[.08], text="hi")
        for body in ("exit 3", "echo no", "echo '{}'", """echo '{"error": "no model"}'; exit 1"""):
            with self.subTest(body=body):
                self.script(body)
                engine = self.engine()
                with mock.patch.object(engine, "_packages", return_value=(True, "")), \
                        mock.patch.object(engine, "_load", return_value=python):
                    self.assertEqual(engine.transcribe("song.wav")[0]["text"], "hi")
                with mock.patch.object(engine, "_packages", return_value=(False, "missing")), \
                        self.assertRaisesRegex(RuntimeError, "Speech recognition failed"):
                    engine.transcribe("song.wav")

    def test_other_precision_or_provider_stays_in_python(self):
        self.assertTrue(self.engine(providers=("CPUExecutionProvider",))._runs_natively())
        self.assertFalse(self.engine(quantization="int8")._runs_natively())
        self.assertFalse(self.engine(providers=("CUDAExecutionProvider",))._runs_natively())

    def test_stopping_ends_the_tool_at_once(self):
        class Stopped(Exception):
            pass

        self.script(f"[ $1 = models ] && exit 1\necho $$ > '{self.root}/pid'\necho 'progress:0.1 Working' >&2\nexec sleep 30")
        steps = []

        def progress(fraction, message):
            steps.append(message)
            if message == "" and "Working" in steps:       # the heartbeat
                raise Stopped

        began = time.monotonic()
        with self.assertRaises(Stopped):
            self.engine().transcribe("song.wav", progress)
        self.assertLess(time.monotonic() - began, 10)
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.root / "pid").read_text()), 0)


@unittest.skipUnless(os.name == "posix", "uses a shell script")
class NativeMlxTests(unittest.TestCase):
    """The app's MLX recogniser, stood in for by a small script beside `protoke`."""

    ANSWER = '{"runtime": "mlx-swift 1", "words": [{"text": "hi", "start": 0.08, "end": 0.4}]}'

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.tool = self.root / "protokehear"
        (self.root / "protoke").write_text("")
        self.script(f"cat > '{self.root}/heard'\necho 'progress:0.5 Halfway' >&2\necho '{self.ANSWER}'")
        for patch in (mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": str(self.root / "protoke")}),
                      mock.patch.object(mlx_parakeet.sys, "platform", "darwin"),
                      mock.patch.object(mlx_parakeet.platform, "machine", return_value="arm64"),
                      mock.patch.object(mlx_parakeet, "_complete", return_value=True),
                      mock.patch.object(mlx_parakeet.audio_decode, "decode", return_value=array.array("h", [0, 16384, -32768]).tobytes())):
            patch.start()
            self.addCleanup(patch.stop)
        native._mlx_version.cache_clear()
        self.addCleanup(native._mlx_version.cache_clear)

    def script(self, body, runtime='{"found": true, "version": "mlx-swift 1"}'):
        self.tool.write_text(f"#!/bin/sh\nif [ \"$1\" = runtime ]; then echo '{runtime}'; exit 0; fi\n{body}\n")
        self.tool.chmod(0o755)
        native._mlx_version.cache_clear()

    def without_packages(self):
        return mock.patch.object(mlx_parakeet.importlib.util, "find_spec", return_value=None)

    def test_bundled_tool_needs_no_python_packages_and_hears_16_bit_samples(self):
        with self.without_packages():
            engine, seen = transcribe.create("mlx-parakeet"), []
            self.assertEqual(engine.transcribe("song.wav", lambda *step: seen.append(step)),
                             [{"text": "hi", "start": 0.08, "end": 0.4}])
        self.assertIn((0.5, "Halfway"), seen)
        self.assertEqual(list(array.array("f", (self.root / "heard").read_bytes())), [0.0, 0.5, -1.0])

    def test_a_tool_that_cannot_run_here_is_not_offered(self):
        self.script("exit 1", runtime='{"found": false, "version": "mlx-swift 1", "error": "no GPU"}')
        with self.without_packages():
            self.assertFalse(mlx_parakeet.MlxParakeetEngine.availability()[0])
            self.assertEqual(transcribe.earlier_identities("mlx-parakeet"), [])

    def test_missing_weights_without_a_downloader_is_not_offered(self):
        with self.without_packages(), mock.patch.object(mlx_parakeet, "_complete", return_value=False):
            self.assertFalse(mlx_parakeet.MlxParakeetEngine.availability()[0])

    def test_failure_uses_the_python_engine_or_says_it_failed(self):
        self.script("""echo '{"error": "out of memory"}'; exit 1""")
        engine = mlx_parakeet.MlxParakeetEngine(ffmpeg="ffmpeg")
        with mock.patch.object(engine, "_packages", return_value=(True, "")), mock.patch.object(engine, "_python", return_value=["python"]):
            self.assertEqual(engine.transcribe("song.wav"), ["python"])
        self.assertTrue(engine.fell_back)
        with mock.patch.object(engine, "_packages", return_value=(False, "missing")), \
                self.assertRaisesRegex(transcribe.EngineFailed, "out of memory"):
            engine.transcribe("song.wav")

    def test_nothing_sung_is_an_empty_answer(self):
        self.script("""echo '{"words": []}'""")
        self.assertEqual(mlx_parakeet.MlxParakeetEngine(ffmpeg="ffmpeg").transcribe("song.wav"), [])

    def test_a_download_that_fails_leaves_the_next_recogniser(self):
        with mock.patch.object(mlx_parakeet.MlxParakeetEngine, "availability", return_value=(True, "")), \
                mock.patch.object(mlx_parakeet, "_complete", return_value=False), \
                mock.patch.object(mlx_parakeet.hub, "pinned_snapshot", side_effect=OSError("offline")), \
                self.assertRaisesRegex(transcribe.EngineFailed, "could not be downloaded: offline"):
            engine = mlx_parakeet.MlxParakeetEngine(ffmpeg="ffmpeg")
            engine.transcribe("song.wav")

    def test_words_of_earlier_python_releases_are_still_found(self):
        compared = {"parakeet-mlx": "0.8.1", "mlx": "0.32.5"}
        for installed, wanted in ((compared, [compared]), ({"parakeet-mlx": "0.8.1", "mlx": "0.31.0"}, None), ({}, [compared])):
            def version(name):
                if name not in installed:
                    raise importlib.metadata.PackageNotFoundError(name)
                return installed[name]

            with self.subTest(installed=installed), mock.patch("importlib.metadata.version", side_effect=version):
                current = transcribe.cache_identity("mlx-parakeet")
                self.assertEqual(current["runtime"], {"native": "mlx-swift 1"})
                earlier = transcribe.earlier_identities("mlx-parakeet")
                self.assertEqual([row["runtime"] for row in earlier], wanted or [installed, compared])
                if installed:
                    # Exactly what the app saved before it had its own recogniser.
                    with mock.patch.object(native, "mlx_version", return_value=None):
                        self.assertEqual(earlier[0], transcribe.cache_identity("mlx-parakeet"))


class RecogniseSongTests(unittest.TestCase):
    """Which recogniser a studio song gets, and which saved words it keeps."""

    def setUp(self):
        import app
        import stage_health

        self.app, self.health, self.stages = app, stage_health, stage_health.Stages()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.song = self.root / "Song.wav"
        self.song.write_bytes(b"sound")
        self.tried = []
        for patch in (mock.patch.object(platform_support, "cache_dir", return_value=str(self.root)),
                      mock.patch.object(app, "log"),
                      mock.patch.object(app, "run_transcription", side_effect=self.recognise),
                      mock.patch.object(transcribe, "candidates", side_effect=lambda name: ["mlx-parakeet", "onnx-parakeet"] if name == "auto" else [name]),
                      mock.patch.object(transcribe, "remembered", side_effect=lambda name: ["mlx-parakeet", "onnx-parakeet"] if name == "auto" else [name]),
                      mock.patch.object(transcribe, "cache_identity", side_effect=lambda name, command=None, packages=False: self.identity(name, "python" if packages else "new")),
                      mock.patch.object(transcribe, "earlier_identities", side_effect=lambda name, command=None: [self.identity(name, "python"), self.identity(name, "old")])):
            patch.start()
            self.addCleanup(patch.stop)
        self.fails, self.silent, self.python = set(), set(), False

    @staticmethod
    def identity(name, version):
        return {"engine": name, "model": "m", "runtime": {"native": version}}

    def recognise(self, job, item, settings, source=None, output=None):
        self.tried.append(settings["engine"])
        if settings["engine"] in self.fails:
            raise transcribe.EngineFailed("Speech recognition failed: out of memory")
        path = output(types.SimpleNamespace(name=settings["engine"], fell_back=self.python))
        if settings["engine"] in self.silent:
            Path(path).write_text("[]")
            raise self.app.NoTimedWords("nothing")
        Path(path).write_text('[{"text": "hi", "start": 0, "end": 1}]')
        return path

    def run_song(self, **settings):
        return self.app.recognise_song({}, {"audio": str(self.song)}, settings, self.stages, "studio", None)

    def record(self):
        return self.stages.records["recognition"]

    def test_the_next_recogniser_takes_over_and_is_named(self):
        self.fails = {"mlx-parakeet"}
        self.run_song()
        self.assertEqual(self.tried, ["mlx-parakeet", "onnx-parakeet"])
        self.assertEqual((self.record()["status"], self.record()["engine"]), (self.health.SUCCEEDED, "onnx-parakeet"))

    def test_words_from_the_next_recogniser_are_kept(self):
        # Hand corrections belong to them, also when the first recogniser works again.
        self.fails = {"mlx-parakeet"}
        first, _ = self.run_song()
        self.fails.clear()
        self.tried.clear()
        self.assertEqual((self.run_song()[0], self.tried), (first, []))
        self.assertEqual((self.record()["status"], self.record()["engine"]), (self.health.REUSED, "onnx-parakeet"))

    def test_removing_the_model_keeps_the_words_it_recognised(self):
        first, _ = self.run_song()
        self.tried.clear()
        for left in (["onnx-parakeet"], ["macwhisper"]):
            with self.subTest(left=left), mock.patch.object(transcribe, "candidates", return_value=left):
                self.assertEqual((self.run_song()[0], self.tried), (first, []))
        gone = transcribe.EngineUnavailable("The speech model is not installed.")
        with mock.patch.object(transcribe, "candidates", side_effect=gone):
            self.assertEqual((self.run_song()[0], self.tried), (first, []))
            self.song.write_bytes(b"another sound")
            with self.assertRaises(transcribe.EngineUnavailable):
                self.run_song()
        self.silent = {"mlx-parakeet"}
        with self.assertRaises(self.app.NoTimedWords):
            self.run_song()
        with mock.patch.object(transcribe, "candidates", side_effect=gone):
            self.assertEqual(Path(self.run_song()[0]).read_text(), "[]", "an instrumental stays one")

    def test_words_the_python_package_made_say_so(self):
        self.python = True
        first, _ = self.run_song()
        self.assertEqual(self.record()["runtime"], "native python")
        self.python = False
        self.tried.clear()
        self.assertEqual((self.run_song()[0], self.tried), (first, []))

    def test_a_chosen_recogniser_is_not_replaced(self):
        self.fails = {"mlx-parakeet"}
        with self.assertRaises(transcribe.EngineFailed):
            self.run_song(engine="mlx-parakeet")
        self.assertEqual(self.tried, ["mlx-parakeet"])

    def test_stopping_does_not_start_another_recogniser(self):
        import threading

        stop = self.app.RenderStopped
        with mock.patch.object(self.app, "run_transcription", side_effect=stop) as run, self.assertRaises(stop):
            self.run_song()
        self.assertEqual(run.call_count, 1)
        # An error while stopping is not a reason to go on either.
        cancel = threading.Event()
        cancel.set()
        with mock.patch.object(self.app, "run_transcription", side_effect=OSError) as run, self.assertRaises(stop):
            self.app.recognise_song({"_cancel": cancel}, {"audio": str(self.song)}, {}, self.stages, "studio", None)
        self.assertEqual(run.call_count, 1)

    def test_any_error_leaves_the_next_recogniser(self):
        def recognise(job, item, settings, **options):
            if settings["engine"] == "mlx-parakeet":
                raise ImportError("no mlx")
            return self.recognise(job, item, settings, **options)

        with mock.patch.object(self.app, "run_transcription", side_effect=recognise):
            self.run_song()
        self.assertEqual(self.record()["engine"], "onnx-parakeet")

    def test_hearing_nothing_settles_only_the_first_choice(self):
        self.silent = {"onnx-parakeet", "mlx-parakeet"}
        with self.assertRaises(self.app.NoTimedWords):
            self.run_song(engine="onnx-parakeet")
        self.silent = {"mlx-parakeet"}
        with self.assertRaises(self.app.NoTimedWords):
            self.run_song()
        self.assertEqual(self.tried, ["onnx-parakeet", "mlx-parakeet"])
        self.tried.clear()
        self.run_song()
        self.assertEqual((self.tried, self.record()["engine"]), ([], "mlx-parakeet"))

    def test_words_asked_for_again_are_the_ones_kept(self):
        self.run_song()
        self.fails = {"mlx-parakeet"}
        again, _ = self.run_song(reuseJson=False)
        self.assertEqual(self.record()["engine"], "onnx-parakeet")
        self.assertEqual(self.run_song()[0], again)

    def test_saved_words_are_reused_also_from_the_earlier_release(self):
        with mock.patch.object(transcribe, "cache_identity", side_effect=lambda name, command=None, packages=False: self.identity(name, "old")):
            earlier, _ = self.run_song()
        self.tried.clear()
        self.assertEqual(self.run_song()[0], earlier)
        self.assertEqual((self.tried, self.record()["status"], self.record()["runtime"]), ([], self.health.REUSED, "native old"))
        self.assertNotEqual(self.run_song(reuseJson=False)[0], earlier)
        self.assertEqual(self.tried, ["mlx-parakeet"])


class PlatformSupportTests(unittest.TestCase):
    def test_a_default_font_is_offered_and_listed(self):
        self.assertIn(platform_support.default_font(),
                      platform_support.font_choices())

    def test_ffmpeg_hint_is_actionable(self):
        self.assertTrue(platform_support.ffmpeg_install_hint().strip())

    def test_cache_directory_is_under_the_home_directory(self):
        self.assertTrue(platform_support.cache_dir().endswith(
            "protoke"))

    def test_revealing_a_missing_path_is_a_no_op(self):
        self.assertFalse(platform_support.reveal(""))
        self.assertFalse(platform_support.reveal("/no/such/file/here.mp4"))


@unittest.skipUnless(sys.version_info >= (3, 11), "tomllib is in the standard library from 3.11")
class PackagingTests(unittest.TestCase):
    """An installed copy must carry every module the app imports."""

    def test_pyproject_lists_every_module(self):
        import tomllib

        manifest = tomllib.loads((TOOL / "pyproject.toml").read_text())
        listed = set(manifest["tool"]["setuptools"]["py-modules"])
        present = {path.stem for path in TOOL.glob("*.py")}
        self.assertEqual(present - listed, set(),
                         "module present but not packaged")
        self.assertEqual(listed - present, set(),
                         "packaged module does not exist")

    def test_pyproject_lists_every_package(self):
        """py-modules only covers loose files; sub-packages need finding too.

        ``separate`` shipped missing once because only ``transcribe*`` was
        listed, and nothing failed until an installed copy was run.
        """
        import fnmatch

        manifest = tomllib_load(TOOL / "pyproject.toml")
        patterns = manifest["tool"]["setuptools"]["packages"]["find"]["include"]
        packages = {path.parent.name for path in TOOL.glob("*/__init__.py")}
        for package in sorted(packages):
            self.assertTrue(
                any(fnmatch.fnmatch(package, rule) for rule in patterns),
                f"{package}/ is a package but no include pattern matches it")

    def test_entry_point_target_exists(self):
        import app

        manifest = tomllib_load(TOOL / "pyproject.toml")
        script = manifest["project"]["scripts"]["protoke"]
        module, _, function = script.partition(":")
        self.assertEqual(module, "app")
        self.assertTrue(callable(getattr(app, function)))


def tomllib_load(path):
    import tomllib

    return tomllib.loads(path.read_text())


class ModelCachedTests(unittest.TestCase):
    def test_translates_the_onnx_asr_alias_to_its_repository(self):
        with tempfile.TemporaryDirectory() as home:
            snap = Path(home, "hub", "models--istupakov--parakeet-tdt-0.6b-v2-onnx", "snapshots",
                        "0bbb45a3365852604aef28b538a8f066f4ccaa85")
            with mock.patch.dict(os.environ, {"HF_HOME": home}, clear=False):
                os.environ.pop("HF_HUB_CACHE", None)
                self.assertFalse(onnx_parakeet.model_is_cached("nemo-parakeet-tdt-0.6b-v2"))
                snap.mkdir(parents=True)
                self.assertFalse(onnx_parakeet.model_is_cached("nemo-parakeet-tdt-0.6b-v2"))  # empty snapshot
                (snap / "vocab.txt").write_text("x")
                self.assertTrue(onnx_parakeet.model_is_cached("nemo-parakeet-tdt-0.6b-v2"))
                self.assertFalse(onnx_parakeet.model_is_cached("nemo-parakeet-tdt-0.6b-v3"))
                old = snap.with_name("abc")  # another commit doesn't count
                snap.rename(old)
                self.assertFalse(onnx_parakeet.model_is_cached("nemo-parakeet-tdt-0.6b-v2"))


if __name__ == "__main__":
    unittest.main()
