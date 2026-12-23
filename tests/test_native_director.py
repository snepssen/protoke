"""The studio's use of the native Auto Director planner and its fallback."""
import importlib.util
import json
import os
import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import native_director

REQUEST = {"structure": {}, "words": [], "controls": {}}


class NativeDirectorTests(unittest.TestCase):
    def tool(self, folder, body):
        path = Path(folder) / "protoke"
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return str(path)

    def test_no_tool_means_python_planner(self):
        with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": ""}):
            self.assertIsNone(native_director.plan(REQUEST))
        with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": "/nonexistent/protoke"}):
            self.assertIsNone(native_director.plan(REQUEST))

    def test_failures_and_malformed_answers_fall_back(self):
        with tempfile.TemporaryDirectory() as folder:
            for body in ('echo \'{"error": "KeyError"}\'; exit 2', "echo not json", 'echo \'{"plan": []}\'',
                         "sleep 5"):
                with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": self.tool(folder, body)}):
                    self.assertIsNone(native_director.plan(REQUEST, timeout=1), body)

    def test_unserialisable_request_falls_back(self):
        with tempfile.TemporaryDirectory() as folder:
            with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": self.tool(folder, "cat >/dev/null; echo {}")}):
                self.assertIsNone(native_director.plan({"structure": {"x": float("nan")}}))
                self.assertIsNone(native_director.plan({"structure": {"x": object()}}))

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    def test_answer_is_passed_through_and_request_reaches_the_tool(self):
        answer = {"plan": {"schema": "protoke.scene-plan/2"}, "structure": {"channels": {}}, "summary": "1 scenes"}
        with tempfile.TemporaryDirectory() as folder:
            seen = Path(folder) / "seen.json"
            body = f"[ \"$1 $2 $3\" = \"director plan -\" ] || exit 9\ncat > '{seen}'\necho '{json.dumps(answer)}'"
            with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": self.tool(folder, body)}):
                self.assertEqual(native_director.plan({"words": [{"text": "café"}]}), answer)
            self.assertEqual(json.loads(seen.read_text()), {"words": [{"text": "café"}]})

    def test_compile_without_a_cache_folder_or_tool_falls_back(self):
        with tempfile.TemporaryDirectory() as folder:
            with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": self.tool(folder, "exit 2")}):
                self.assertIsNone(native_director.compile_plan({}, {}, cache=None, duration=1.0))
                self.assertIsNone(native_director.compile_plan({}, {}, cache=folder, duration=1.0))
        with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": ""}):
            self.assertIsNone(native_director.compile_plan({}, {}, cache=None, duration=1.0))

    @unittest.skipUnless(os.name == "posix", "uses a shell script")
    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the optional NumPy")
    def test_compile_draws_only_missing_known_images_inside_the_cache(self):
        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder) / "cache"
            def compiled(assets):
                answer = {"layers": [{"kind": "text"}], "signals": [], "assets": assets}
                body = f"[ \"$2\" = compile ] || exit 9\ncat >/dev/null\necho '{json.dumps(answer)}'"
                with mock.patch.dict(os.environ, {"PROTOKE_DIRECTOR_CLI": self.tool(folder, body)}):
                    return native_director.compile_plan({}, {}, cache=cache, duration=1.0)
            light = {"path": str(cache / "soft-light-1.png"), "function": "soft_light", "arguments": []}
            self.assertEqual(compiled([light]), ([{"kind": "text"}], []))
            drawn = (cache / "soft-light-1.png").stat().st_mtime_ns
            compiled([light])
            self.assertEqual((cache / "soft-light-1.png").stat().st_mtime_ns, drawn)
            self.assertIsNone(compiled([{**light, "function": "_png"}]))
            self.assertIsNone(compiled([{**light, "path": str(Path(folder) / "outside.png")}]))
            self.assertIsNone(compiled([{**light, "path": str(cache / ".." / "outside.png")}]))
            self.assertFalse((Path(folder) / "outside.png").exists())


if __name__ == "__main__":
    unittest.main()
