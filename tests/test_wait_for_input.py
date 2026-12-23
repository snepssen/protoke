"""The service watches its input for the parent's end without holding the process up."""
import os
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WATCH = """import threading, sys, platform_support
done = threading.Event()
threading.Thread(target=lambda: (platform_support.wait_for_input(), done.set()), daemon=True).start()
"""


class WaitForInputTests(unittest.TestCase):
    def child(self, code):
        env = {**os.environ, "PYTHONPATH": str(ROOT)}
        process = subprocess.Popen([sys.executable, "-c", WATCH + code], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        self.addCleanup(lambda: (process.kill(), process.wait(), process.stdin.close(), process.stdout.close()))
        return process

    def test_it_returns_when_the_parent_closes_the_pipe(self):
        process = self.child("print(done.wait(.5), flush=True); print(done.wait(30), flush=True)")
        self.assertEqual(process.stdout.readline().strip(), b"False")
        process.stdin.close()
        self.assertEqual(process.stdout.readline().strip(), b"True")

    def test_a_library_can_be_loaded_meanwhile(self):
        try:
            import numpy  # noqa: F401
        except ImportError:
            self.skipTest("NumPy is not installed.")
        process = self.child("import time; time.sleep(1); import numpy; print('loaded', flush=True)")
        self.assertEqual(self.line(process).strip(), b"loaded")

    def line(self, process):
        """The pipe stays open here, as a parent leaves it, and a stuck child ends the wait."""
        from threading import Timer
        timer = Timer(60, process.kill)
        timer.start()
        try:
            return process.stdout.readline()
        finally:
            timer.cancel()


if __name__ == "__main__":
    unittest.main()
