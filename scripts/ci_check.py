#!/usr/bin/env python3
"""Exercise the renderer, project files, optional ORT and packaged startup."""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
from urllib.request import build_opener, ProxyHandler, Request
import wave
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import lyric_sync
import platform_support

RATE = 16000
FRAMES = 96
DURATION = FRAMES / 60
# The two occurrences have distinct intervals. The reference omits an
# unwritten response and includes one written word with deliberately unknown timing.
TIMED = [{"text": "écho", "start": .25, "end": .50},
         {"text": "écho", "start": .65, "end": .90},
         {"text": "星", "start": 1.05, "end": 1.28}]
CLICKS = (.25, .65, 1.05)


def png(path, rgb=(15, 20, 42)):
    def part(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data)))

    header = struct.pack(">2I5B", 64, 64, 8, 2, 0, 0, 0)
    body = (b"\x00" + bytes(rgb) * 64) * 64
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", header) +
                     part(b"IDAT", zlib.compress(body)) + part(b"IEND", b""))


def fixtures(directory):
    audio = directory / "fixture.wav"
    samples = [0] * round(RATE * DURATION)
    for clock in CLICKS:
        start = round(clock * RATE)
        samples[start] = 27000
        # A short, programmatically synthesized voiced vowel. No recording,
        # voice model, artist data, eSpeak executable or network is required.
        for i in range(1, int(.14 * RATE)):
            t = i / RATE
            env = min(1, i / 80, (int(.14 * RATE) - i) / 220)
            samples[start + i] = round(env * sum(
                a * math.sin(2 * math.pi * h * 155 * t)
                for h, a in ((1, 1200), (3, 1100), (4, 1900), (7, 400), (9, 350))))
    with wave.open(str(audio), "wb") as file:
        file.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        file.writeframes(struct.pack(f"<{len(samples)}h", *samples))
    (directory / "fixture.words.json").write_text(json.dumps(TIMED, ensure_ascii=False), encoding="utf-8")
    (directory / "fixture.md").write_text("Fixture\nécho écho 星 silence\n", encoding="utf-8")
    png(directory / "fixture.png")
    return audio


def offline_environment(scratch):
    env = dict(os.environ)
    env.update(PYTHONPATH=str(ROOT / "scripts/ci/offline"), HF_HUB_OFFLINE="1",
               TRANSFORMERS_OFFLINE="1", PROTOKE_PYTHON=sys.executable, TMPDIR=str(scratch),
               TMP=str(scratch), TEMP=str(scratch), XDG_CONFIG_HOME=str(scratch / "config"),
               XDG_CACHE_HOME=str(scratch / "cache"), PROTOKE_DIAGNOSTICS_ROOT=str(scratch / "diagnostics"))
    return env


def run(argv, env=None, capture=False, cwd=None):
    if capture:
        return subprocess.check_output(argv, env=env, cwd=cwd, timeout=100)
    subprocess.run(argv, env=env, cwd=cwd, timeout=120, check=True)


def api(ready, endpoint, data=None):
    session = json.loads(ready.read_bytes())
    if not session["url"].startswith("http://127.0.0.1:"):
        raise ValueError("The service selected a non-loopback address.")
    payload = json.dumps(data).encode() if data is not None else None
    request = Request(session["url"] + "/" + endpoint, data=payload,
                      headers={"X-Protoke-Token": session["token"], "Content-Type": "application/json"})
    with build_opener(ProxyHandler({})).open(request, timeout=30) as reply:
        return json.load(reply)


@contextmanager
def process(command, environment, cwd=None):
    # Keep inherited output outside the disposable fixture directory. On
    # Windows a renderer may hold the stdio handle until process teardown.
    with tempfile.TemporaryFile() as log:
        proc = subprocess.Popen(command, env=environment, cwd=cwd, stdin=subprocess.PIPE, stdout=log, stderr=log)
        try:
            yield proc
        except Exception:
            size = log.seek(0, os.SEEK_END)
            log.seek(max(0, size - 6000))
            print(log.read().decode(encoding="utf-8", errors="replace"), file=sys.stderr)
            raise
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                if os.name == "nt":
                    # End the fixture's renderer too, so no descendant keeps
                    # the temp files or inherited output handles open.
                    subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                                   capture_output=True, timeout=10)
                else:
                    proc.terminate()
                try:
                    proc.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=4)


def ready_file(proc, scratch, pointer=None):
    deadline = time.monotonic() + 35
    while time.monotonic() < deadline and proc.poll() is None:
        path = scratch / "ready.json"
        if pointer and pointer.is_file():
            path = Path(pointer.read_text(encoding="utf-8"))
        if path.is_file() and path.stat().st_size:
            return path
        time.sleep(.15)
    raise RuntimeError(f"No native backend handshake. Child status is {proc.poll()}.")


def result(ready, job, allowed):
    deadline = time.monotonic() + 80
    while time.monotonic() < deadline:
        status = api(ready, f"api/status/{job}")
        if status["status"] in allowed:
            return status
        if status["status"] != "running":
            raise RuntimeError(json.dumps({"errors": status["errors"], "log": status["log"]}))
        time.sleep(.2)
    raise RuntimeError(f"Timed out waiting for {job}.")


def check_movie(movie, ffmpeg, geometry):
    probe = platform_support.find_ffprobe(ffmpeg)
    streams = json.loads(run([probe, "-v", "error", "-show_streams", "-of", "json", movie], capture=True))
    video = next(row for row in streams["streams"] if row["codec_type"] == "video")
    width, height = (1080, 1920) if geometry == "portrait" else (1920, 1080)
    assert (video["width"], video["height"], video["avg_frame_rate"]) == (width, height, "60/1"), video
    raw = run([ffmpeg, "-v", "error", "-i", movie, "-an", "-vf", "scale=160:120",
               "-f", "rawvideo", "-pix_fmt", "rgb24", "-threads", "1", "-"], capture=True)
    pixels = 160 * 120 * 3
    assert len(raw) >= int((DURATION - .10) * 60) * pixels
    green = []
    for frame in range(len(raw) // pixels):
        view = raw[frame * pixels:(frame + 1) * pixels]
        green.append(any(g > 125 and r < 100 and b < 100 for r, g, b in zip(view[0::3], view[1::3], view[2::3])))
    second = round(CLICKS[1] * 60)
    for target in (round(CLICKS[0] * 60), second):
        assert any(green[target - 1:target + 3]), (geometry, target, green)
        assert not any(green[target - 6:target - 2]), (geometry, target, green)
    pcm = run([ffmpeg, "-v", "error", "-i", movie, "-vn", "-ac", "1", "-ar", str(RATE),
               "-f", "s16le", "-"], capture=True)
    for at in CLICKS:
        peak = round(at * RATE)
        hits = struct.unpack_from("<640h", pcm, (peak - 320) * 2)
        assert max(abs(value) for value in hits) > 4000, (geometry, at)


def backend(backend_root):
    tool = platform_support.find_ffmpeg()
    if not tool:
        raise RuntimeError("FFmpeg with libass is required for CI integration.")
    private = Path(tempfile.mkdtemp(prefix="protoke-acceptance-"))
    try:
        env = offline_environment(private)
        run([sys.executable, "-c", """import socket
try:
    socket.getaddrinfo("offline-test.invalid", 80)
except PermissionError:
    print("Non-loopback DNS blocked")
else:
    raise SystemExit("Offline guard was not loaded")"""], env=env)
        for geometry in ("landscape", "portrait"):
            path = private / geometry
            path.mkdir()
            audio = fixtures(path)
            ready = path / "ready.json"
            with process([sys.executable, "-B", backend_root / "app.py", "--native-service", ready],
                         env) as proc:
                ready_file(proc, path)
                assert api(ready, "api/defaults")["ffmpeg"]
                settings = {"tracks": [{"audio": str(audio)}], "format": geometry, "waveform": "off",
                            "separateVocals": False, "preset": "ultrafast", "accent": "#00FF00",
                            "inactive": "#AAAAAA", "active": "#FFFFFF", "reuseJson": True}
                job = api(ready, "api/studio/prepare", settings)["jobId"]
                summary = result(ready, job, {"review"})["review"][0]
                track = api(ready, f"api/studio/{job}/0/track")
                words = track["words"]
                assert sum(w["text"] == "écho" for w in words) == 2, words
                assert any(w["text"] == "星" for w in words), words
                # A public branch before the unified timeline still requires
                # recording the legacy draft decision. The sixth-pass tree
                # must accept the same fixture without a timing-edit request.
                if not (backend_root / "performance_timing.py").exists():
                    pending = track["pendingWord"]
                    assert pending is not None
                    api(ready, "api/studio/word", {"jobId": job, "track": 0, "word": pending, "leaveUntimed": True})
                api(ready, "api/studio/render", {"jobId": job, "protectOutputs": True})
                movie, = result(ready, job, {"done"})["results"]
                check_movie(movie, tool, geometry)
                print(f"{geometry}: ready, rendered, timed frames and audio clicks verified")
    finally:
        import shutil
        shutil.rmtree(private)


def gui(executable):
    with tempfile.TemporaryDirectory(prefix="protoke-start-") as directory:
        scratch = Path(directory)
        env = offline_environment(scratch)
        pointer = scratch / "backend-path"
        env["PROTOKE_CI_READY_POINTER"] = str(pointer)
        env.pop("PROTOKE_BACKEND", None)
        command, cwd = [executable], scratch
        if executable.suffix.lower() == ".cmd":
            command, cwd = ["cmd.exe", "/D", "/C", executable.name], executable.parent
        with process(command, env, cwd=cwd) as proc:
            address = ready_file(proc, scratch, pointer)
            if not api(address, "api/defaults")["ffmpeg"] or proc.poll() is not None:
                raise RuntimeError("The packaged frontend did not finish starting its local renderer.")
            print("Packaged frontend launched and reached its local backend.")


def ort():
    import base64

    import numpy as np
    import onnxruntime

    # Minimal authored ONNX IR 8 Identity graph. One float tensor in and out,
    # no external references. The byte fixture has no learned parameters.
    graph = base64.b64decode("CAg6QQoQCgFYEgFZIghJZGVudGl0eRILQ0kgaWRlbnRpdHlaDwoBWBIKCggIARIECgIIAWIPCgFZEgoKCAgBEgQKAggBQgIQDQ==")
    session = onnxruntime.InferenceSession(graph, providers=["CPUExecutionProvider"])
    x = np.array([3.25], dtype=np.float32)
    result, = session.run(None, {"X": x})
    np.testing.assert_array_equal(x, result)
    print(f"ONNX Runtime {onnxruntime.__version__} CPU fixture passed")


def legacy():
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "fixture.sync.json"
        lines = [[{"text": "écho", "start": .25, "end": .5},
                  {"text": "écho", "start": .65, "end": .9, "timing_reliable": False},
                  {"text": "星", "start": 1.05, "end": 1.28, "timing_reliable": False}]]
        identity = hashlib.sha256(json.dumps(lines, sort_keys=True).encode()).hexdigest()
        path.write_text(json.dumps({"source": identity, "edits": {"1": [.66, .91], "2": None}}), encoding="utf-8")
        draft = lyric_sync.Draft(path, lines, DURATION)
        assert draft.pending() is None
        words, _ = draft.resolved()
        assert words[1]["manual"] and words[1]["start"] == .66
        assert words[2].get("timing_reliable") is False
        print("Read legacy Sync manual lock and untimed decision")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("check", choices=("backend", "gui", "ort", "legacy", "fixture"))
    parser.add_argument("--exe", type=Path)
    parser.add_argument("--backend", type=Path, help="Override the source tree for the backend render fixture.")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.check == "backend":
        backend(args.backend.resolve() if args.backend else ROOT)
    elif args.check == "fixture":
        if not args.output:
            parser.error("--output is required for fixture generation.")
        args.output.mkdir()
        print(fixtures(args.output))
    elif args.check == "gui":
        if not args.exe:
            parser.error("--exe is required for the native startup smoke.")
        gui(args.exe.resolve())
    else:
        {"legacy": legacy, "ort": ort}[args.check]()


if __name__ == "__main__":
    main()
