"""Audio as mono samples, from the app's own tool or from FFmpeg.

`protoke audio decode` (macos/Sources/ProtokeAudio) gives the same samples as
the FFmpeg commands below, bit for bit for lossless files. FFmpeg takes over
for anything the tool does not read, and when there is no tool.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys

#: What each caller asks FFmpeg for, by format name.
FORMATS = {"f32": ["-f", "f32le"], "s16": ["-c:a", "pcm_s16le", "-f", "s16le"],
           "voice": ["-f", "f32le"]}
VOICE_BAND = "highpass=f=180,lowpass=f=3400"


class DecodeError(RuntimeError):
    """Neither decoder could read the file."""


def tool():
    path = os.environ.get("PROTOKE_DIRECTOR_CLI")
    return path if path and os.path.isfile(path) and os.access(path, os.X_OK) else None


def native(path, rate, kind="f32", seconds=None, timeout=1800):
    """The samples as bytes from the app's tool, or None."""
    command = tool()
    if not command or sys.byteorder != "little":
        return None
    limit = ["--seconds", str(seconds)] if seconds is not None else []
    try:
        result = subprocess.run([command, "audio", "decode", "--rate", str(rate), "--format", kind, *limit,
                                 os.path.abspath(path), "-"], capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    width = 2 if kind == "s16" else 4
    usable = result.returncode == 0 and len(result.stdout) >= width and len(result.stdout) % width == 0
    return result.stdout if usable else None


def decode(path, ffmpeg, rate, kind="f32", seconds=None, timeout=1800):
    """Little-endian mono samples at `rate`: 32-bit floats, or 16-bit integers for "s16"."""
    samples = native(path, rate, kind, seconds, timeout)
    if samples is not None:
        return samples
    if not ffmpeg:
        raise DecodeError("This audio needs FFmpeg, which was not found.")
    command = [ffmpeg, "-v", "error", *(["-t", str(seconds)] if seconds is not None else []), "-i", str(path),
               "-map", "0:a:0", *(["-af", VOICE_BAND] if kind == "voice" else []),
               "-ac", "1", "-ar", str(rate), *FORMATS[kind], "pipe:1"]
    result = subprocess.run(command, capture_output=True, timeout=timeout)
    width = 2 if kind == "s16" else 4
    if result.returncode or len(result.stdout) < width:
        raise DecodeError((result.stderr or b"").decode("utf-8", "replace")[-350:].strip() or "It holds no audio.")
    return result.stdout[:len(result.stdout) // width * width]


def info(path):
    """Rate, channels and exact length of a lossless file, or None.

    Compressed files carry an encoder delay that FFprobe reports and the
    evidence keeps, so they still go to FFprobe.
    """
    command = tool()
    if not command:
        return None
    try:
        result = subprocess.run([command, "audio", "info", os.path.abspath(path)], capture_output=True, timeout=30)
        found = json.loads(result.stdout) if result.returncode == 0 else {}
    except (OSError, subprocess.TimeoutExpired, ValueError):
        return None
    return found if found.get("lossless") and found.get("frames") else None
