"""Parakeet in the app's own tools, without any Python speech package.

`protoke recognise` (macos/Sources/ProtokeRecognition) runs the same model
files as `onnx-asr` and returns the same words on the compared songs
(scripts/recognition_oracle.py). It needs the tool and an ONNX Runtime library,
both of which the app can bundle.

`protokehear` (macos/Sources/ProtokeMLX) does the same for `parakeet-mlx` on
Apple silicon's GPU (scripts/mlx_oracle.py). The app bundles it beside
`protoke`, with MLX's compiled shaders.
"""

from __future__ import annotations

import functools
import json
import os
import queue
import subprocess
import tempfile
import threading

#: How often a waiting caller is told the last progress again, so a cancelled
#: job stops within a moment rather than at the end of a long part.
HEARTBEAT = 0.5


class NativeFailure(RuntimeError):
    """The tool ran and did not give words."""


def library():
    """The ONNX Runtime the tool will open, or None."""
    named = os.environ.get("PROTOKE_ONNX_LIBRARY")
    tool = os.environ.get("PROTOKE_DIRECTOR_CLI")
    if named:
        candidates = [named]
    elif tool:
        root = os.path.dirname(os.path.dirname(os.path.realpath(tool)))
        candidates = [os.path.join(root, "Frameworks", "libonnxruntime.dylib"),
                      os.path.join(root, "lib", "libonnxruntime.so")]
    else:
        candidates = []
    return next((path for path in candidates if os.path.isfile(path)), None)


def available():
    tool = os.environ.get("PROTOKE_DIRECTOR_CLI")
    return bool(tool) and os.path.isfile(tool) and os.access(tool, os.X_OK) and library() is not None


@functools.lru_cache(maxsize=4)
def _version(tool, named, modified):
    try:
        return json.loads(subprocess.run([tool, "runtime"], capture_output=True, text=True, timeout=10).stdout).get("version")
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return None


def runtime_version():
    """The version of the ONNX Runtime the tool opens, or None."""
    if not available():
        return None
    path = library()
    return _version(os.environ["PROTOKE_DIRECTOR_CLI"], path, os.stat(path).st_mtime_ns)


def mlx_tool():
    """The app's MLX recogniser, or None."""
    tool = os.environ.get("PROTOKE_DIRECTOR_CLI")
    path = os.path.join(os.path.dirname(os.path.realpath(tool)), "protokehear") if tool else None
    return path if path and os.path.isfile(path) and os.access(path, os.X_OK) else None


@functools.lru_cache(maxsize=4)
def _mlx_version(tool, modified):
    try:
        # The first start compiles the shaders for this GPU.
        report = json.loads(subprocess.run([tool, "runtime"], capture_output=True, text=True, timeout=60).stdout)
        return report.get("version") if report.get("found") else None
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return None


def mlx_version():
    """The MLX release the app's recogniser runs, or None when it cannot run here."""
    tool = mlx_tool()
    return _mlx_version(tool, os.stat(tool).st_mtime_ns) if tool else None


def transcribe(samples, model, progress):
    """Word records for float32 mono samples at 16 kHz, from ONNX Runtime."""
    return _recognise([os.environ["PROTOKE_DIRECTOR_CLI"], "recognise", "--model", model, "--library", library()],
                      samples, progress)


def transcribe_mlx(samples, model, progress):
    """Word records for float32 mono samples at 16 kHz, from MLX."""
    return _recognise([mlx_tool(), "recognise", "--model", model], samples, progress)


def _recognise(command, samples, progress):
    """`progress(fraction, message)` may raise to stop the work; the tool is
    ended before the exception leaves here."""
    # Unnamed files: nothing is left behind if this process is killed.
    with tempfile.TemporaryFile() as source, tempfile.TemporaryFile() as answer:
        samples.tofile(source)
        source.seek(0)
        try:
            worker = subprocess.Popen([*command, "-"], stdin=source, stdout=answer, stderr=subprocess.PIPE,
                                      text=True, errors="replace")
        except OSError as exc:
            raise NativeFailure(str(exc)) from exc
        try:
            follow(worker, progress)
        finally:
            if worker.poll() is None:
                worker.kill()
            worker.wait()
        answer.seek(0)
        text = answer.read()
    try:
        document = json.loads(text)
    except ValueError:
        document = None
    if worker.returncode != 0 or not isinstance(document, dict) or not isinstance(document.get("words"), list):
        reason = document.get("error") if isinstance(document, dict) else None
        raise NativeFailure(reason or f"the recogniser stopped (code {worker.returncode})")
    return document["words"]


def follow(worker, progress):
    """Pass progress on until the tool closes its end."""
    lines = queue.Queue()

    def read():
        with worker.stderr:
            for line in worker.stderr:
                lines.put(line)
        lines.put(None)

    threading.Thread(target=read, daemon=True).start()
    fraction = 0.0
    while True:
        try:
            line = lines.get(timeout=HEARTBEAT)
        except queue.Empty:
            progress(fraction, "")
            continue
        if line is None:
            worker.wait()
            return
        if not line.startswith("progress:"):
            continue        # the runtime's own warnings
        value, _, message = line[len("progress:"):].strip().partition(" ")
        try:
            fraction = float(value)
        except ValueError:
            continue
        progress(fraction, message)
