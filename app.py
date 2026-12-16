#!/usr/bin/env python3
"""
Protoke — browser GUI + processing backend.

Pipeline per song:
  1. transcribe          -> word-timed transcript JSON  (or reuse existing .json)
  2. lyrics_engine       -> karaoke .ass subtitles (3 colours + black outline)
  2b. face_render        -> optional protogen-style face as a second .ass track
  3. ffmpeg              -> centre-cropped cover + audio + burned-in subtitles
                            at 1920x1080 or 1080x1920, 60fps .mp4

Runs on macOS, Windows and Linux. Which transcription engines are usable is
decided by ``transcribe.probe()`` rather than assumed anywhere here.

Run:  python3 app.py          (opens http://127.0.0.1:8765 in your browser)
Test: python3 app.py --render --audio a.wav --json t.json --cover c.jpg --out o.mp4
"""

import argparse
import contextlib
import errno
import hashlib
import json
import math
import mimetypes
import os
import pickle
import re
import secrets
import signal
import sqlite3
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import webbrowser
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import audio_visuals
import components
import diagnostics
import diagnostic_fixture
import face_audio
import face_expression
import face_matrix
import face_presets
import face_preview
import face_render
import lyrics_engine
import lyrics_align
import lyric_sync
import ipa_model
import karaoke_timing
import party_motion
import performance_timing
import acoustic_performance
import artwork
import director
import music_structure
import platform_support
import portable_project
import render_composition
import render_usage
import separate
import stem_evidence
import track_assets
import transcribe
import video_effects
import video_formats
import visual_automation

PORT = 8765
HERE = os.path.dirname(os.path.abspath(__file__))

DEFAULTS = {
    "accent": "#FFD400",    # word being voiced
    "active": "#FFFFFF",    # active line
    "inactive": "#8A99A8",  # next (inactive) line — steel grey
    "font": platform_support.default_font(),
    "sizeMode": "default",   # big | default | dense
    "smartSize": False,      # pick size mode per track automatically
    "spacing": "tight",      # tight | normal | wide
    "lineCount": 5,          # stable lyric lines visible together
    "lyricPosition": "lower",  # lower | center
    "lineGap": 1.2,
    "visualMode": "ambient",  # still | ambient | party
    "partyEffect": "shuffle",
    "lyricPalette": "custom",
    "motionControls": None,   # older clients and the CLI use the visual mode
    "extremeMode": False,      # explicit photosensitive/strobe opt-in
    "waveform": "center",     # off | center | bottom | side
    "bpm": 0,                 # 0 estimates tempo for Party Hard
    "mwCmd": transcribe.macwhisper.DEFAULT_COMMAND,
    "engine": transcribe.AUTOMATIC,
    "face": False,              # protogen-style animated face overlay
    "faceColor": "",            # blank follows the sung-word colour
    "facePlacement": face_render.DEFAULT_PLACEMENT,
    "faceScale": face_render.DEFAULT_SCALE,
    "faceGlow": True,
    "faceMotion": 1.0,          # how freely the invisible head moves
    "faceBlink": face_expression.BLINK_EVERY,   # seconds between blinks
    "faceDials": None,          # a face dialled in through the editor
    "faceStyle": face_render.SOLID,   # solid outlines, or an LED cell grid
    "faceColumns": face_matrix.DEFAULT_COLUMNS,
    "faceVocals": True,         # animate from audio between timed lyrics
    "separateVocals": True,     # use the cached vocal stem when available
    "separationQuality": separate.FAST,
    "keepVocalStem": False,     # leave the separated vocal beside the track
    "faceExpression": face_expression.DEFAULT_EXPRESSION,
    "preset": "medium",
    "renderer": "automatic",
    "automationPreset": "off",
    "automationIntensity": 1.0,
    "automationRoutes": None,
    "acousticQuality": "standard",
    "stemMode": "automatic",
    "lyricFree": False,
    "director": False,              # automatic creative direction (scene plan)
    "directorIntensity": "moderate",
    "directorCreativity": "moderate",
    "directorAesthetic": "elegant",
    "directorSeed": 0,              # 0: derived from the recording; Auto draws a new one
    "directorReducedMotion": False,
    "format": "landscape",
}

#: Settings the browser sends and the renderer understands. Kept in one place
#: so a new control cannot be silently dropped between the two.
SETTING_KEYS = (
    "accent", "active", "inactive", "activeColors", "font", "sizeMode", "smartSize",
    "spacing", "lineCount", "lyricPosition", "lineGap", "visualMode",
    "lyricPalette", "partyEffect", "motionControls",
    "extremeMode", "waveform", "effectColors", "bpm", "mwCmd", "engine", "face", "faceColor",
    "facePlacement", "faceScale", "faceGlow", "faceMotion", "faceVocals",
    "faceStyle", "faceColumns", "faceBlink", "faceDials",
    "separateVocals", "separationQuality", "keepVocalStem", "faceExpression",
    "reuseJson", "outputDir", "lyricsFile", "format", "karaokePresentation", "renderer",
)


DIRECTOR_KEYS = ("director", "directorIntensity", "directorCreativity", "directorAesthetic",
                 "directorSeed", "directorReducedMotion")
AUTOMATION_KEYS = ("automationPreset", "automationIntensity", "automationRoutes",
                   "acousticQuality", "stemMode", "lyricFree") + DIRECTOR_KEYS
SETTING_KEYS += AUTOMATION_KEYS


def normalise_settings(settings):
    """Apply the rules the UI also enforces, so headless runs match it.

    The face and the equaliser are alternatives: the face carries the motion
    that the bars used to, and running both crowds the frame.
    """
    if settings.get("renderer") not in ("automatic", "native", "compatibility"):
        settings["renderer"] = "automatic"
    if settings.get("automationPreset") not in visual_automation.PRESETS:
        settings["automationPreset"] = "off"
    if settings.get("stemMode") not in stem_evidence.MODES:
        settings["stemMode"] = "automatic"
    if settings.get("acousticQuality") not in tuple(stem_evidence.QUALITIES):
        settings["acousticQuality"] = "standard"
    settings["automationIntensity"] = visual_automation.number(settings.get("automationIntensity"), 1, 0, 1.5)
    settings["director"] = settings.get("director") is True
    for key, choices in (("directorIntensity", tuple(director.INTENSITY)), ("directorCreativity", tuple(director.CREATIVITY)),
                         ("directorAesthetic", director.AESTHETICS)):
        if settings.get(key) not in choices:
            settings[key] = DEFAULTS[key]
    seed = settings.get("directorSeed")
    settings["directorSeed"] = seed if isinstance(seed, int) and not isinstance(seed, bool) and 0 <= seed < 2 ** 31 else 0
    settings["directorReducedMotion"] = settings.get("directorReducedMotion") is True
    routes = settings.get("automationRoutes")
    settings["automationRoutes"] = ([route for raw in routes[:48]
                                     if (route := visual_automation.sanitise(raw))]
                                    if isinstance(routes, list) else None)
    if settings.get("face"):
        settings["waveform"] = "off"
    effect = settings.get("partyEffect")
    settings["partyEffect"] = (effect if isinstance(effect, str)
                                and effect in party_motion.EFFECT_LABELS else "shuffle")
    controls = settings.get("motionControls")
    if isinstance(controls, dict):
        controls = motion_controls(controls)
        settings["motionControls"] = controls
        if settings["partyEffect"] == "shuffle" and not controls["enabled"]:
            controls["frame"] = False
        settings["visualMode"] = "party" if (
            controls["frame"] or controls["lights"] or controls["hue"] or settings.get("extremeMode")
        ) else "still"
    else:
        settings["motionControls"] = None
    return settings


MOTION_DEFAULTS = {
    "frame": False, "frameSpeed": 1.0, "frameStrength": 0.8,
    "lights": True, "lightsSpeed": 0.75, "lightsStrength": 0.55,
    "hue": False, "hueSpeed": 1.0, "hueStrength": 0.65,
    "enabled": [*party_motion.MOTIONS, "vhs"],
}


def motion_controls(values):
    def bounded(key, low, high):
        try:
            number = float(values.get(key, MOTION_DEFAULTS[key]))
        except (TypeError, ValueError):
            number = MOTION_DEFAULTS[key]
        return min(high, max(low, number)) if math.isfinite(number) else MOTION_DEFAULTS[key]

    controls = {}
    for key in ("frame", "lights", "hue"):
        controls[key] = bool(values.get(key, MOTION_DEFAULTS[key]))
        controls[key + "Strength"] = bounded(key + "Strength", 0.0, 1.0)
        controls[key + "Speed"] = bounded(key + "Speed", 0.25, 2.0)
    controls["frameSpeed"] = min((0.5, 1.0, 2.0), key=lambda speed: abs(speed - controls["frameSpeed"]))
    enabled = values.get("enabled")
    controls["enabled"] = [effect for effect in MOTION_DEFAULTS["enabled"]
                           if not isinstance(enabled, list) or effect in enabled]
    return controls


def usage_store():
    return render_usage.Store(os.path.join(platform_support.config_dir(), "render-usage.sqlite3"))


JOBS = {}        # job_id -> state dict
JOBS_LOCK = threading.Lock()
PROJECT_IMPORTS = {}
PROJECT_IMPORTS_LOCK = threading.Lock()
SERVER_TOKEN = secrets.token_urlsafe(32)
MAX_REQUEST_BYTES = 1_000_000


# ---------------------------------------------------------------- ffmpeg pick

FFMPEG = platform_support.find_ffmpeg()
FFPROBE = platform_support.find_ffprobe(FFMPEG)
DIAGNOSTICS = None
DIAGNOSTIC_FIXTURE_LOCK = threading.Lock()
DIAGNOSTIC_FIXTURE_RESULT = None


def support_event(code, **details):
    if DIAGNOSTICS is not None:
        DIAGNOSTICS.event(code, **details)


def diagnostic_snapshot():
    model = ipa_model.status()
    dependencies = diagnostics.dependency_info(FFMPEG, model["installed"], model["revision"]).copy()
    dependencies["hardwareEncoders"] = render_composition.encoder_capabilities(FFMPEG, FFPROBE)
    dependencies["recognition"] = [{"engine": engine["name"], "available": engine["available"],
                                    "model": transcribe.cache_identity(engine["name"])["model"]}
                                   for engine in transcribe.probe()]
    dependencies["separation"] = [{"engine": engine["name"], "available": engine["available"]}
                                  for engine in separate.probe()]
    return DIAGNOSTICS.snapshot(render_composition.capabilities(), dependencies, DIAGNOSTIC_FIXTURE_RESULT)


@contextlib.contextmanager
def diagnostic_session():
    global DIAGNOSTICS
    try:
        DIAGNOSTICS = diagnostics.Session(diagnostics.session_directory())
    except OSError:
        pass
    try:
        yield
    finally:
        if DIAGNOSTICS is not None:
            try:
                DIAGNOSTICS.close()
            except OSError:
                pass
            DIAGNOSTICS = None


# ------------------------------------------------------------------ helpers

def log(job, msg):
    print(f"[Protoke] {msg}", flush=True)
    with JOBS_LOCK:
        job["log"].append(f"[{time.strftime('%H:%M:%S')}] {msg}")
    if report := job.get("_report"):
        report({"message": msg})


def set_state(job, **kw):
    with JOBS_LOCK:
        job.update(kw)
    if report := job.get("_report"):
        report({"state": kw})


class RenderProcessFailure(RuntimeError):
    def __init__(self, code, message):
        super().__init__(f"{code} · {message}")
        self.code = code


class ExportRetryRequired(RuntimeError):
    pass


class RenderStopped(Exception):
    pass


def check_render_stop(job):
    cancel = job.get("_cancel")
    if cancel is not None and cancel.is_set():
        raise RenderStopped()


def stop_studio_render(job):
    """Called under JOBS_LOCK, shared with encoder start and output publication."""
    job["_cancel"].set()
    job["cancelRequested"] = True
    worker = job.get("_worker")
    if worker is not None and worker.poll() is None:
        try:
            if os.name == "posix":
                os.killpg(worker.pid, signal.SIGTERM)
            else:
                worker.terminate()
        except ProcessLookupError:
            pass
    for key in ("_encoder", "_frame_source"):
        process = job.get(key)
        if process is not None and process.poll() is None:
            try:
                process.terminate()
            except ProcessLookupError:
                pass


def audio_duration(path):
    try:
        r = subprocess.run(
            [FFPROBE, "-v", "error", "-show_entries", "format=duration",
             "-of", "default=noprint_wrappers=1:nokey=1", path],
            capture_output=True, text=True, timeout=30)
        return float(r.stdout.strip())
    except Exception:
        return None


def escape_for_subtitles_filter(path):
    """Escape a subtitle filename through FFmpeg's two filter parsers.

    The subtitles option parses ``:`` and quotes, then the filter graph parses
    separators and quotes again. The result is inserted without outer quotes;
    quoting it in the graph makes an apostrophe consume the following filters.
    """
    option = path.replace("\\", "\\\\").replace(":", "\\:").replace("'", "\\'")
    return "".join("\\" + char if char in "\\'[],;" else char
                   for char in option)


# ------------------------------------------------------------------ pipeline

class NoTimedWords(RuntimeError):
    pass


def run_transcription(job, item, settings, source=None, output=None):
    """Transcribe one track with the chosen engine, saving <audio>.words.json."""
    audio = item["audio"]
    out_json = output or os.path.splitext(audio)[0] + ".words.json"
    engine_name = settings.get("engine") or transcribe.AUTOMATIC
    set_state(job, stage="transcribing")

    try:
        engine = transcribe.create(
            engine_name, ffmpeg=FFMPEG,
            command=settings.get("mwCmd", DEFAULTS["mwCmd"]))
    except transcribe.EngineUnavailable as exc:
        raise RuntimeError(str(exc)) from exc

    log(job, f"Transcribing with {engine.label}")

    def report(fraction, message):
        # Transcription owns the first 35% of the job's progress bar.
        set_state(job, progress=max(0.0, min(1.0, fraction)) * 0.35)
        if message:
            log(job, message)

    words = transcribe.normalise_words(
        engine.transcribe(source or audio, progress=report))
    if not words:
        raise NoTimedWords(
            f"{engine.label} produced no word timings for "
            f"{os.path.basename(audio)}.")
    lyric_sync.write_json(out_json, words)
    log(job, f"Transcript saved: {os.path.basename(out_json)} "
             f"({len(words)} words)")
    return out_json


def prepare_cover(cover, out_dir, format_name, profile=None):
    """Centre-crop cover art once, at the selected output dimensions."""
    profile = profile or video_formats.get_video_format(format_name)
    width, height = profile["width"], profile["height"]
    scaled = os.path.join(
        out_dir, f"._cover_{width}x{height}_{uuid.uuid4().hex[:8]}.png")
    r = subprocess.run(
        [FFMPEG, "-y", "-i", cover,
         "-vf", f"scale={width}:{height}:force_original_aspect_ratio=increase,"
                f"crop={width}:{height},setsar=1",
         "-frames:v", "1", scaled],
        capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("Cover art preparation failed: " + r.stderr[-400:])
    return scaled


def render_video(job, audio, cover, ass_path, out_path, preset="medium",
                 format_name="landscape", settings=None, face_path=None, analysis=None,
                 profile=None, lyric_words=(), vocal_stem=None, motion_seed=None, allow_native=True, evidence=None,
                 direction=None):
    if not FFMPEG:
        raise RuntimeError(
            "No ffmpeg with subtitle (libass) support was found. Install it "
            "with: " + platform_support.ffmpeg_install_hint())
    check_render_stop(job)
    dur = audio_duration(audio)
    settings = settings or DEFAULTS
    profile = profile or video_formats.get_video_format(format_name)
    with tempfile.TemporaryDirectory(prefix="protoke-render-") as directory:
        prepared_cover = prepare_cover(cover, directory, format_name, profile)
        equaliser_path = None
        equaliser_asset = None
        party_commands = None
        motion_map = None
        effects = []
        if settings.get("waveform", "off") != "off":
            if analysis is None:
                pcm = os.path.join(directory, "mix.wav")
                audio_visuals.decode_wav(audio, pcm, FFMPEG)
                vocal_pcm = preview_vocal(job, vocal_stem, directory)
                analysis = analyse_track(pcm, settings, vocal_pcm)
            path = os.path.join(directory, "equaliser.ass")
            audio_visuals.write_equaliser(path, analysis, profile, settings, lyric_words,
                                          checkpoint=lambda: check_render_stop(job))
            equaliser_asset = path
            equaliser_path = escape_for_subtitles_filter(path)
        selection = settings.get("renderer", "automatic") if allow_native else "compatibility"
        automated = automation_active(settings)
        fallback = None
        if selection != "compatibility":
            fallback = render_composition.incompatible(settings, dur)
            if not fallback:
                try:
                    if settings.get("visualMode") == "party" and analysis is None and not settings.get("director"):
                        pcm = os.path.join(directory, "mix.wav")
                        audio_visuals.decode_wav(audio, pcm, FFMPEG)
                        analysis = analyse_track(pcm, settings)
                    if automated and evidence is None:
                        evidence, _ = prepare_evidence(job, audio, settings)
                    render_native_video(job, audio, prepared_cover, ass_path, out_path,
                                        dur, profile, face_path, equaliser_asset, words=lyric_words,
                                        settings=settings, evidence=evidence, analysis=analysis, direction=direction)
                    return effects
                except ExportRetryRequired:
                    raise
                except (RuntimeError, OSError) as exc:
                    check_render_stop(job)
                    fallback = str(exc)
            if selection == "native" and not automated:
                raise RuntimeError(f"{fallback} Choose the Compatibility renderer to export this composition.")
            if (render_composition.executable() or render_composition.portable_executable()) and not automated:
                log(job, f"Using the compatibility renderer. {fallback}")
        if automated:
            raise RuntimeError((fallback or "The Compatibility renderer is selected.")
                               + " Musical automation requires Native GPU. Choose a supported Look or turn off musical automation.")
        if settings.get("visualMode") == "party":
            party_commands, motion_map, effects = prepare_party(
                job, audio, settings, directory, profile, dur, analysis,
                motion_seed=motion_seed)
        support_event("RENDER.COMPATIBILITY", renderer="compatibility", encoder="libx264",
                      dimensions=(profile["width"], profile["height"], 60))
        encode_video(job, audio, prepared_cover, ass_path, out_path, duration=dur,
                     preset=preset, profile=profile, settings=settings,
                     face_path=face_path, party_commands=party_commands,
                     equaliser_path=equaliser_path, motion_map=motion_map)
    return effects


def render_native_video(job, audio, cover, lyrics, destination, duration, profile,
                        face=None, equaliser=None, *, words=(), settings=None, evidence=None, analysis=None,
                        direction=None):
    backend, cli = render_composition.selected_renderer()
    if not cli:
        raise RuntimeError("The native rendering executable is unavailable.")
    with tempfile.TemporaryDirectory(prefix=".protoke-gpu-", dir=os.path.dirname(os.path.abspath(destination))) as folder:
        scene = os.path.join(folder, "composition.json")
        document = render_composition.recipe(profile, duration, cover, lyrics, face, equaliser, words=words,
                                             settings=settings, evidence=evidence, analysis=analysis,
                                             direction=direction)
        lyric_sync.write_json(scene, document)
        muxed = os.path.join(folder, "export.mp4")
        set_state(job, stage="rendering")
        if backend == "webgpu" or not render_composition.capabilities().get("directEncoding"):
            render_portable_video(job, cli, scene, document, audio, muxed, duration, backend=backend)
        else:
            video = os.path.join(folder, "video.mp4")
            support_event("RENDER.STARTED", renderer="metal", encoder="h264_videotoolbox",
                          dimensions=(document["width"], document["height"], 60))
            log(job, "Rendering with Metal and the H.264 hardware encoder…")
            try:
                run_encoder(job, [cli, scene, "--output", video, "--bitrate", "12000000"], duration,
                            failed_tool="Native rendering")
            except RuntimeError as error:
                check_render_stop(job)
                log(job, f"Retrying Metal composition with software video encoding. {error}")
                render_portable_video(job, cli, scene, document, audio, muxed, duration, backend="metal")
            else:
                run_encoder(job, [FFMPEG, "-y", "-i", video, "-i", audio, "-map", "0:v:0", "-map", "1:a:0",
                                  "-c:v", "copy", "-c:a", "aac", "-b:a", "320k",
                                  "-movflags", "+faststart", "-progress", "pipe:1", "-nostats",
                                  "-loglevel", "error", muxed], None)
        with JOBS_LOCK:
            check_render_stop(job)
            job["_published"] = publish_video(muxed, destination, job.get("_output_policy", "replace"))


def render_portable_video(job, cli, scene, document, audio, destination, duration, *, preview=None, backend="webgpu"):
    compositor = "Metal" if backend == "metal" else "WebGPU"
    source = [cli, scene, "--output", "-"]
    audio_slice = {}
    if preview is not None:
        frame, frames = preview
        rate = document["frameRate"]["denominator"] / document["frameRate"]["numerator"]
        source += ["--start-frame", str(frame), "--frames", str(frames)]
        audio_slice = {"start": frame * rate, "length": frames * rate}
    rate = document["frameRate"]
    dimensions = (document["width"], document["height"], round(rate["numerator"] / rate["denominator"]))
    device = render_composition.probe_encoder(FFMPEG, "h264", *dimensions, ffprobe=FFPROBE) if preview is None else None
    if device:
        name, setup, options = device
        began = time.monotonic()
        support_event("RENDER.STARTED", renderer=backend, encoder=name, dimensions=dimensions)
        log(job, f"Rendering with {compositor} and FFmpeg {name} via a bounded BGRA readback pipe…")
        command = render_composition.frame_pipe_command(FFMPEG, document, audio, destination,
                                                       [*options, "-b:v", "12000000"])
        command[1:1] = setup
        try:
            run_encoder(job, command, duration, failed_tool=name, frame_source=source)
            return
        except RuntimeError as error:
            check_render_stop(job)
            if isinstance(error, RenderProcessFailure) and error.code.startswith("RENDER."):
                raise
            render_composition.mark_encoder_failed(name, *dimensions)
            if time.monotonic() - began > 10:
                raise ExportRetryRequired(f"{error} Retry this export to use software encoding.") from error
            support_event("ENCODE.FALLBACK", renderer=backend, encoder="libx264", cause="ENCODE.FAILED")
            log(job, f"Retrying with software video encoding. {error}")
    support_event("RENDER.STARTED", renderer=backend, encoder="libx264", dimensions=dimensions)
    log(job, f"Rendering with {compositor} and FFmpeg software H.264 via a bounded BGRA readback pipe…")
    software = render_composition.SOFTWARE_ENCODER
    if preview is not None:
        software = ("-vf", "scale=out_color_matrix=bt709,format=yuv420p", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "18")
    command = render_composition.frame_pipe_command(FFMPEG, document, audio, destination, software, **audio_slice)
    run_encoder(job, command, duration, failed_tool="Portable GPU render", frame_source=source)



def party_bpm(settings):
    try:
        bpm = float(settings.get("bpm") or 0)
    except (TypeError, ValueError):
        return None
    return max(40.0, min(bpm, 240.0)) if bpm > 0 else None


def analyse_track(pcm, settings, vocal_pcm=None):
    return audio_visuals.analyse(
        pcm, spectrum=settings.get("waveform", "off") != "off",
        party=settings.get("visualMode") == "party", bpm=party_bpm(settings),
        vocal_pcm=vocal_pcm)


def preview_vocal(job, stem, directory):
    if not stem:
        return None
    path = os.path.join(directory, "vocals.wav")
    try:
        audio_visuals.decode_wav(stem, path, FFMPEG)
        return path
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as exc:
        log(job, f"Vocal preview unavailable: {exc}")
        return None


def prepare_party(job, audio, settings, directory, profile, duration, analysis=None,
                  motion_seed=None):
    extreme = bool(settings.get("extremeMode"))
    controls = settings.get("motionControls")
    if extreme:
        log(job, "WARNING: Extreme strobe enabled — output requires a "
                 "photosensitivity warning")
    if analysis is None:
        bpm = party_bpm(settings)
        log(job, "Party Hard: analysing volume and beat onsets"
                 + (f" at {bpm:g} BPM" if bpm else " across the track"))
        rate = video_effects.PARTY_SAMPLE_RATE
        samples = video_effects.decode_for_tempo(audio, FFMPEG, None, rate)
        strength, beats = video_effects.party_timeline(samples, rate, bpm)
    else:
        strength, beats = analysis.strength, analysis.beats
    if not any(value > 0 for _, value in strength):
        log(job, "Party Hard: no audible sections detected")
        return None, None, []
    log(job, f"Motion & light: {len(beats)} detected beats")
    path = os.path.join(directory, "party.cmd")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(video_effects.party_command_script(
            strength, beats, extreme, analysis.beat_offset if analysis else 0, controls))
    motion_map = None
    effects = []
    if controls is None or controls["frame"]:
        plan = (analysis.motion if analysis and analysis.motion
                else party_motion.Plan.from_audio(strength, beats))
        plan = plan.select(settings.get("partyEffect", "shuffle"), motion_seed,
                           controls["enabled"] if controls else None,
                           controls["frameSpeed"] if controls else 1)
        start = analysis.origin if analysis else 0.0
        length = duration or strength[-1][0]
        magnitude = controls["frameStrength"] if controls else 1
        if magnitude and plan.beats and (plan.order or plan.vhs is not None):
            set_state(job, stage="motion")
            motion_map = party_motion.write_map(
                os.path.join(directory, "motion.raw"), profile, plan, length,
                origin=start, extreme=extreme, strength=magnitude,
                checkpoint=lambda: check_render_stop(job))
            effects = plan.used(start, length)
    return escape_for_subtitles_filter(path), motion_map, effects


def encode_video(job, audio, prepared_cover, ass_path, out_path, duration,
                 preset, profile, settings, face_path, party_commands,
                 equaliser_path=None, motion_map=None):
    sub = escape_for_subtitles_filter(ass_path)
    face = escape_for_subtitles_filter(face_path) if face_path else None
    filters, audio_map = video_effects.build_filter_graph(
        profile, sub, settings, face_path=face, party_commands=party_commands,
        equaliser_path=equaliser_path, motion_map=motion_map)
    cmd = [FFMPEG, "-y", "-loop", "1", "-framerate", "60", "-i", prepared_cover,
           "-i", audio]
    if motion_map:
        cmd += ["-f", "rawvideo", "-pixel_format", "gray16le", "-video_size", motion_map.video_size,
                "-framerate", str(party_motion.FRAME_RATE), "-i", motion_map.path]
    cmd += ["-filter_complex", filters,
           "-map", "[video]", "-map", audio_map,
           "-c:v", "libx264", "-preset", preset, "-crf", "18",
           "-pix_fmt", "yuv420p", "-r", "60",
           "-c:a", "aac", "-b:a", "320k",
           "-shortest", "-movflags", "+faststart",
           "-progress", "pipe:1", "-nostats", "-loglevel", "error"]
    if duration and duration > 0:
        cmd += ["-t", f"{duration:.6f}"]
    log(job, "Rendering video with ffmpeg…")
    set_state(job, stage="rendering")
    if "_cancel" not in job:
        run_encoder(job, cmd + [out_path], duration)
        return
    # Stage beside the destination so publish is atomic, even on another volume.
    with tempfile.TemporaryDirectory(prefix=".protoke-render-", dir=os.path.dirname(out_path)) as directory:
        staged = os.path.join(directory, "render.mp4")
        run_encoder(job, cmd + [staged], duration)
        with JOBS_LOCK:
            check_render_stop(job)
            published = publish_video(staged, out_path, job.get("_output_policy", "replace"))
            job["_published"] = published


def publish_video(staged, destination, policy):
    if policy == "replace":
        os.replace(staged, destination)
        return destination
    stem, suffix = os.path.splitext(destination)
    attempt = destination
    number = 2
    while True:
        try:
            try:
                os.link(staged, attempt)
            except OSError as exc:
                if exc.errno not in (errno.EPERM, errno.ENOTSUP):
                    raise
                # Removable volumes may not support hard links. Reserve the name exclusively.
                with open(attempt, "xb"):
                    pass
                try:
                    os.replace(staged, attempt)
                except OSError:
                    os.unlink(attempt)
                    raise
            return attempt
        except FileExistsError:
            if policy != "keep":
                raise ValueError(f"{os.path.basename(destination)} already exists. Choose how to handle it.")
            attempt = f"{stem} ({number}){suffix}"
            number += 1


def run_encoder(job, cmd, duration, failed_tool="ffmpeg", frame_source=None):
    raw = None
    with tempfile.TemporaryFile() as diagnostics:
        with JOBS_LOCK:
            check_render_stop(job)
            if frame_source:
                raw = subprocess.Popen(frame_source, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                       stderr=diagnostics)
                if "_cancel" in job:
                    job["_frame_source"] = raw
            try:
                proc = subprocess.Popen(cmd, stdin=raw.stdout if raw else subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            except BaseException:
                if raw:
                    raw.kill()
                    raw.wait()
                    job.pop("_frame_source", None)
                raise
            finally:
                if raw:
                    raw.stdout.close()
            if "_cancel" in job:
                job["_encoder"] = proc
        monitor_encoder(job, proc, duration, failed_tool, raw, diagnostics)


def monitor_encoder(job, proc, duration, failed_tool, raw, diagnostics):
    from collections import deque
    err_lines = deque(maxlen=32)

    def watch_err():
        err_lines.extend(proc.stderr)

    reader = threading.Thread(target=watch_err, daemon=True)
    reader.start()
    try:
        for line in proc.stdout:
            if line.startswith("out_time_ms=") and duration:
                try:
                    done = int(line.split("=")[1]) / 1_000_000 / duration
                    set_state(job, progress=0.40 + min(done, 1.0) * 0.60)
                except ValueError:
                    pass
        proc.wait()
        reader.join()
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
            reader.join()
        proc.stderr.close()
        proc.stdout.close()
        try:
            if raw:
                if proc.returncode != 0 and raw.poll() is None:
                    raw.terminate()
                try:
                    raw.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    raw.kill()
                    raw.wait()
        finally:
            with JOBS_LOCK:
                job.pop("_encoder", None)
                job.pop("_frame_source", None)
    check_render_stop(job)
    if proc.returncode != 0 or (raw and raw.returncode != 0):
        size = diagnostics.seek(0, os.SEEK_END)
        diagnostics.seek(max(0, size - 1600))
        source_error = diagnostics.read().decode("utf-8", errors="replace").strip()
        encoder_error = "".join(err_lines)[-800:].strip()
        reason = source_error or encoder_error
        failure = reason.casefold()
        graphics = bool(source_error) or failed_tool == "Native rendering"
        code = ("RENDER.DEVICE_LOST" if any(word in failure for word in ("device lost", "device removed", "device hung"))
                else "RENDER.SHADER" if "shader" in failure
                else "RENDER.MEMORY" if "out of memory" in failure
                else "RENDER.FAILED" if graphics else "ENCODE.FAILED")
        # A terminated renderer after an encoder failure can report a broken
        # pipe. Keep the encoder as the cause in that case.
        if proc.returncode != 0 and encoder_error and "broken pipe" in failure:
            code, reason = "ENCODE.FAILED", encoder_error
        support_event(code)
        raise RenderProcessFailure(code, f"{failed_tool} failed. {reason}")


def process_item(job, item, settings):
    return render_item(job, prepare_item(job, item, settings))


def neutral_artwork(folder):
    path = os.path.join(folder, "neutral.ppm")
    with open(path, "wb") as handle:
        handle.write(b"P6\n16 16\n255\n" + bytes((17, 22, 36)) * 256)
    return path


def automation_active(settings):
    return (settings.get("automationPreset", "off") != "off" or bool(settings.get("automationRoutes"))
            or settings.get("director") is True)


def direction_for(job, prepared, settings):
    """The scene plan for this song and these controls, reused from `<audio>.scene.json` when it matches.

    Analysis (evidence, structure, artwork) is cached separately, so a new seed or other controls only
    replan; nothing here reruns speech or acoustic inference."""
    if not settings.get("director"):
        return None
    audio = prepared["audio"]
    evidence = prepared.get("evidence")
    if evidence is None:
        evidence, _ = prepare_evidence(job, audio, settings)
        prepared["evidence"] = evidence
    structure = prepared.get("structure")
    if structure is None:
        structure = music_structure.analyse(evidence, prepared.get("acoustic"), FFMPEG)
        prepared["structure"] = structure
    art = prepared.get("artworkAnalysis")
    if art is None and prepared.get("cover") and not prepared.get("defaultCover"):
        try:
            art = artwork.analyse(prepared["cover"], os.path.join(platform_support.cache_dir(), "artwork"),
                                  FFMPEG, FFPROBE, acoustic_performance.command())
        except (OSError, ValueError, subprocess.SubprocessError, KeyError, IndexError) as exc:
            log(job, f"Artwork analysis unavailable; using the artwork as one layer. {exc}")
            art = {}
        prepared["artworkAnalysis"] = art
    identity = performance_timing.identity(audio)
    seed = settings.get("directorSeed") or int(identity[:8], 16) % 2 ** 31
    controls = [settings.get(k) for k in ("directorIntensity", "directorCreativity", "directorAesthetic",
                                          "directorReducedMotion", "format")]
    acoustic = bool(prepared.get("acoustic"))
    words = prepared["draft"].resolved()[0] if prepared.get("draft") else []
    # the saved plan is reused while the song, controls, seed and inputs match, so a reopened project keeps
    # its arrangement exactly even after the analysis code improves
    key = hashlib.sha256(json.dumps([director.VERSION, round(structure.get("duration", 0), 2), controls,
                                     seed, (art or {}).get("subject"), acoustic, sorted({w["text"].lower() for w in words})],
                                    sort_keys=True, default=str).encode()).hexdigest()
    sidecar = performance_timing.sidecar(audio, ".scene.json")
    saved = performance_timing.read(sidecar)
    if saved.get("version") == 1 and saved.get("masterSHA256") == identity and saved.get("key") == key:
        plan = saved["plan"]
    else:
        profile = video_formats.get_video_format(settings["format"])
        plan = director.plan(structure, intensity=settings["directorIntensity"], creativity=settings["directorCreativity"],
                             aesthetic=settings["directorAesthetic"], seed=seed, words=words,
                             acoustic=acoustic, artwork=art, has_artwork=not prepared.get("defaultCover"),
                             reduced_motion=settings.get("directorReducedMotion"), width=profile["width"],
                             height=profile["height"])
        try:
            lyric_sync.write_json(sidecar, {"version": 1, "masterSHA256": identity, "key": key, "plan": plan})
        except OSError:
            pass  # read-only media: the plan still drives this session
        log(job, "Creative direction: " + director.summary(plan))
    return {"plan": plan, "structure": structure, "artwork": art if (art or {}).get("subject") else None,
            "acoustic": acoustic, "cache": os.path.join(platform_support.cache_dir(), "director")}


def directed_style(settings, direction):
    """Lyric colours follow the plan's palette; everything else stays the user's."""
    if not direction:
        return settings
    colours = direction["plan"]["typography"]
    return {**settings, "accent": colours["accent"], "active": colours["active"], "inactive": colours["inactive"],
            "activeColors": None}


def evidence_cache():
    return os.path.join(platform_support.cache_dir(), "musical")


def visual_preferences(audio):
    path = performance_timing.sidecar(audio, ".visual.json")
    saved = performance_timing.read(path)
    settings = saved.get("settings")
    if (isinstance(settings, dict) and saved.get("version") == 1
            and saved.get("masterSHA256") == stem_evidence.identity(audio)):
        return {key: value for key, value in settings.items() if key in AUTOMATION_KEYS}
    return {}


def prepare_evidence(job, audio, settings, vocal=None, declared_sources=None):
    tracks, warnings = stem_evidence.sources(audio, settings["stemMode"], FFPROBE, vocal=vocal, declared_sources=declared_sources)
    if settings["stemMode"] in ("two-stem", "multi-stem"):
        targets = {"vocals", "accompaniment"} if settings["stemMode"] == "two-stem" else {
            "vocals", "drums", "bass", "instrument"}
        if not targets.issubset({source["role"] for source in tracks}):
            try:
                separated, cached = stem_evidence.separate_collection(
                    audio, settings["stemMode"], evidence_cache(), lambda _, message: log(job, message))
                log(job, "Reusing separated musical stems." if cached else "Prepared musical stems.")
                tracks, warnings = stem_evidence.sources(audio, settings["stemMode"], FFPROBE,
                                                         vocal=vocal, separated=separated, declared_sources=declared_sources)
            except (separate.SeparationUnavailable, ImportError, OSError) as exc:
                warnings.append(f"Using available audio sources. {exc}")
    for warning in warnings:
        log(job, warning)
    try:
        evidence = stem_evidence.analyse(tracks, evidence_cache(), FFMPEG, settings["acousticQuality"],
                                        lambda _, message: log(job, message))
    except ImportError as exc:
        raise RuntimeError("The musical analysis runtime requires NumPy. Install the Protoke runtime dependencies.") from exc
    evidence["warnings"] = warnings
    vocal = next((source["path"] for source in tracks if source["role"] == "vocals"
                  and not source["offsetUs"] and abs(source["durationUs"] - tracks[0]["durationUs"]) < 75_000), None)
    return evidence, vocal


def prepare_item(job, item, settings, workspace=None):
    audio = item["audio"]
    restored = visual_preferences(audio) if workspace and not settings.get("_visualOverride") else {}
    settings = normalise_settings({**DEFAULTS, **settings,
                                  **(item.get("_projectSettings", {}) if not settings.get("_visualOverride") else {}),
                                  **restored, **item.get("settings", {})})
    if item.get("recognise") is not None:
        settings["lyricFree"] = not item["recognise"]
    companions = track_assets.resolve_track_assets(audio)
    cover = settings.get("cover") or companions["cover"]
    default_cover = not cover and workspace is not None
    if default_cover:
        cover = neutral_artwork(workspace)
    if not cover:
        raise RuntimeError(
            "No companion artwork found. Add a PNG/JPG with the same track "
            "name or choose fallback cover art.")
    name = os.path.splitext(os.path.basename(audio))[0]
    out_dir = settings.get("outputDir") or os.path.dirname(audio)
    format_name = settings.get("format", DEFAULTS["format"])
    profile = video_formats.get_video_format(format_name)
    out_path = os.path.join(out_dir, video_formats.output_name(audio, format_name))

    tracks = settings.get("_lyricTracks")
    track = lyrics_align.match_track(tracks, audio) if tracks else None
    lyric_path = item.get("lyrics") or (companions["lyrics"] if not track else None)
    pasted = item.get("lyricsText")
    if workspace and "lyricsText" not in item and not item.get("lyrics"):
        written = performance_timing.read(performance_timing.sidecar(audio, ".written-lyrics.json"))
        if written.get("audioSHA256") == performance_timing.identity(audio):
            pasted = written.get("text")
    if workspace and "lyricsText" in item:
        lyric_sync.write_json(performance_timing.sidecar(audio, ".written-lyrics.json"),
                              {"audioSHA256": performance_timing.identity(audio), "text": pasted})
    if pasted:
        track = {"title": "Pasted lyrics", "lines": pasted.splitlines()}
        lyric_path = None
    elif lyric_path:
        track = track_assets.parse_track_lyrics(lyric_path)

    set_state(job, current=os.path.basename(audio), stage="preparingAudio", progress=0.0)
    duration = audio_duration(audio)
    if workspace and (not duration or not math.isfinite(duration) or duration <= 0):
        raise ValueError("This song has no readable audio.")
    evidence = None
    prepared_vocal = None
    if automation_active(settings):
        evidence, prepared_vocal = prepare_evidence(job, audio, settings,
                                                    vocal=None if item.get("_projectStems") else item.get("vocals"),
                                                    declared_sources=item.get("_projectStems"))
    if workspace:
        # A validated collection may deliberately omit an ambiguous or offset vocal.
        # Legacy companion discovery must not reintroduce it into the word clock.
        stem = (prepared_vocal if evidence and settings["stemMode"] != "master"
                else item.get("vocals") or companions["vocals"])
        if stem:
            stem_duration = audio_duration(stem)
            if not stem_duration or abs(stem_duration - duration) > 0.075:
                log(job, "The vocal stem has a different length. Using the original song instead.")
                stem = None
        if not stem and not settings["lyricFree"]:
            stem = vocal_stem_for(job, audio, settings)
        companions["vocals"] = stem

    # 1. transcript — reuse a .json next to the audio, then a previous
    # MacWhisper session on macOS, then transcribe fresh
    tjson = None
    if settings["lyricFree"] and workspace:
        tjson = os.path.join(workspace, "lyric-free.json")
        lyric_sync.write_json(tjson, [])
        track = None
    if not tjson and settings.get("reuseJson", True):
        existing = transcribe.existing_transcript(audio)
        if existing and workspace:
            try:
                existing_words = lyrics_engine.load_words(existing)
                if not existing_words or any(not 0 <= w["start"] < w["end"] <= duration + 0.075 for w in existing_words):
                    raise ValueError("Word times do not match the song duration.")
            except (ValueError, KeyError, TypeError, OSError):
                log(job, "The transcript beside the song does not match its audio clock.")
                existing = None
        if existing:
            log(job, f"Using existing transcript: {os.path.basename(existing)}")
            tjson = existing
        elif not workspace:
            try:
                words = transcribe.macwhisper.words_from_database(audio)
            except Exception:
                words = []
            if words:
                tjson = os.path.splitext(audio)[0] + ".words.json"
                lyric_sync.write_json(tjson, words)
                log(job, f"Reusing earlier MacWhisper transcription "
                         f"({len(words)} words from history)")
    if not tjson:
        cached_asr = None
        if workspace:
            raw_dir = os.path.join(platform_support.cache_dir(), "recognition", "asr")
            os.makedirs(raw_dir, exist_ok=True)
            engine = transcribe.resolve(settings.get("engine") or transcribe.AUTOMATIC).name
            key = hashlib.sha256(json.dumps([performance_timing.identity(audio),
                                            performance_timing.identity(companions["vocals"]) if companions["vocals"] else None,
                                            transcribe.cache_identity(engine, settings.get("mwCmd"))],
                                           sort_keys=True).encode()).hexdigest()
            cached_asr = os.path.join(raw_dir, key + ".json")
        try:
            if cached_asr and settings.get("reuseJson", True) and os.path.isfile(cached_asr):
                tjson = cached_asr
                log(job, "Reusing recognition for the same recording and engine.")
            else:
                tjson = run_transcription(job, item, settings, source=companions["vocals"] if workspace else None,
                                          output=cached_asr)
        except NoTimedWords:
            if track:
                log(job, "No timed words from ASR. The lyric sheet is available for manual sync.")
            else:
                tjson = cached_asr or os.path.splitext(audio)[0] + ".words.json"
                lyric_sync.write_json(tjson, [])
                log(job, "No timed words from ASR. Preparing a lyric-free video.")
    set_state(job, stage="matching", progress=0.35)
    raw_words = lyrics_engine.load_words(tjson) if tjson else []
    raw_transcript = tjson
    asr_words = raw_words
    acoustic = acoustic_path = None
    if workspace:
        # 1a. the native acoustic pass: music-model evidence fused with the recogniser's words, plus the
        # lyric-independent performance timeline the director consumes. Cached; skipped if not set up.
        lyric_text = "\n".join(track_assets.clean_reference_lines(track["lines"])) if track else ""
        acoustic, acoustic_path = acoustic_performance.analyse(
            audio, companions["vocals"], raw_words, lyric_text,
            stage=lambda name: set_state(job, stage="acoustic", progress=0.36),
            progress=lambda fraction: set_state(job, stage="acoustic", progress=0.36 + 0.08 * max(0, min(1, fraction))),
            diagnostic=lambda line: None)
        if acoustic:
            log(job, "Acoustic performance: " + acoustic_performance.summary(acoustic))
            fused = acoustic_performance.fused_words(acoustic)
            if raw_words and fused:
                raw_words = fused
                tjson = os.path.join(workspace, "fused.json")
                lyric_sync.write_json(tjson, fused)

    # 1b. correct the words against the reference lyric sheet, if provided
    if track:
        clean_lines = track_assets.clean_reference_lines(track["lines"])
        trans_words = raw_words
        data, st = lyrics_align.corrected_json(trans_words, clean_lines)
        tjson = os.path.splitext(audio)[0] + ".corrected.json"
        reference = [line["words"] for line in data["lines"]]
        source = os.path.basename(lyric_path) if lyric_path else track["title"]
        log(job, f"Cleaned and aligned lyrics from '{source}': "
                 f"{st['matched']}/{st['ref_words']} words timed, "
                 f"{st['synthesized']} shown without highlighting")
    elif tracks:
        log(job, "WARNING: no matching track title in the lyric sheet — "
                 "using raw transcription")
    else:
        log(job, "WARNING: no companion lyric file found — using raw "
                 "transcription")

    if not settings.get("cover") and not default_cover:
        log(job, f"Using companion artwork: {os.path.basename(cover)}")

    if track:
        duration = duration or max((word["end"] for word in trans_words), default=0.0)
        draft = lyric_sync.Draft(os.path.splitext(audio)[0] + ".sync.json", reference, duration)
    else:
        draft = None
    result = {"audio": audio, "cover": cover, "name": name, "out_dir": out_dir,
            "out_path": out_path, "companions": companions, "settings": settings,
            "transcript": tjson, "draft": draft, "duration": duration,
            "reference": source if track else None, "lyrics": lyric_path, "colour_seed": secrets.randbits(32),
            "rawTranscript": raw_transcript, "defaultCover": default_cover, "evidence": evidence,
            "acoustic": acoustic_path}
    if workspace and not settings["lyricFree"]:
        baseline = draft.resolved()[0] if draft else raw_words
        text = "\n".join(clean_lines) if track else "\n".join(
            " ".join(w["text"] for w in line["words"]) for line in lyrics_engine.group_lines(raw_words))
        generated, edits = performance_timing.recognise(
            audio, companions["vocals"], raw_words, text, baseline, duration,
            lambda stage: set_state(job, stage=stage, progress={
                "articulation": 0.45, "reconstructing": 0.72, "refining": 0.78, "karaoke": 0.85}[stage]),
            lambda message: log(job, message),
            lambda fraction: set_state(job, stage="articulation", progress=0.45 + 0.25 * max(0, min(1, fraction))),
            portable=bool(item.get("_project")))
        result["performance"] = generated
        overlay = karaoke_timing.read_overlay(audio)
        published_legacy = False
        if draft and overlay:
            baseline_words, baseline_lines = draft.resolved()
            published_legacy = karaoke_timing.project_timeline(baseline_words, baseline_lines, overlay, duration)[0] is not baseline_words
        saved = performance_timing.preferences(audio)
        if saved.get("presentation") in performance_timing.MODES:
            settings["karaokePresentation"] = saved["presentation"]
        if generated.get("lines") and not (draft and (draft.edits or published_legacy)):
            result["performanceDraft"] = lyric_sync.Draft(edits, generated["lines"], duration)
            asr, _ = performance_timing.project({}, asr_words, asr_words, duration)
            if asr:
                asr_edits = performance_timing.sidecar(audio, ".observation.sync.json")
                result["observationDraft"] = lyric_sync.Draft(asr_edits, asr, duration)
            result["transcript"] = os.path.join(workspace, "performed.json")
            use_timing_source(result, saved.get("source", "performance"))
    return result


def render_item(job, prepared):
    audio, cover, settings = (prepared[key] for key in ("audio", "cover", "settings"))
    name, out_dir, out_path = (prepared[key] for key in ("name", "out_dir", "out_path"))
    companions, tjson, draft = (prepared[key] for key in ("companions", "transcript", "draft"))
    check_render_stop(job)
    format_name = settings["format"]
    profile = video_formats.get_video_format(format_name)
    if draft is not None:
        _, lines = draft.resolved()
        lyric_sync.write_json(tjson, {"lines": [{"words": line} for line in lines]})

    # 2. subtitles
    set_state(job, stage="styling")
    ass_path = os.path.join(out_dir, name + profile["suffix"] + ".ass")
    words, lines = lyrics_engine.load_transcript(tjson)
    timeline = project_presentation(prepared, words, lines)
    direction = direction_for(job, prepared, settings)
    nwords, nlines, used_mode = style_lyrics(tjson, ass_path, directed_style(settings, direction),
                                             prepared["colour_seed"], timeline=timeline)
    smart_note = " (Smart)" if settings.get("smartSize") else ""
    log(job, f"Styled {nwords} words into {nlines} lyric lines "
             f"— {used_mode} size{smart_note} · "
             f"{settings.get('lineCount', DEFAULTS['lineCount'])} lines · "
             f"{settings.get('lyricPosition', DEFAULTS['lyricPosition'])} · "
             f"{profile['width']}x{profile['height']}")
    set_state(job, progress=0.40)

    # 2b. animated face, on its own subtitle track under the lyrics
    face_path = None
    if settings.get("face"):
        face_path = os.path.join(
            out_dir, name + profile["suffix"] + ".face.ass")
        # The head bobs to the beat, so the face wants a tempo whether or not
        # Party Hard asked for one.
        check_render_stop(job)
        (tempo, beat_phase, beat_confidence), vocals = face_observations(job, prepared)
        check_render_stop(job)
        events, performance = build_face_track(
            job, audio, tjson, face_path, settings, format_name,
            tempo=tempo, beat_phase=beat_phase, vocals=vocals,
            beat_confidence=beat_confidence)
        log(job, f"Face: {events} events · "
                 f"{settings.get('faceStyle', DEFAULTS['faceStyle'])} · "
                 f"{settings.get('faceExpression', DEFAULTS['faceExpression'])}"
                 f" · {settings.get('facePlacement', DEFAULTS['facePlacement'])}"
                 f" · scale {float(settings.get('faceScale', DEFAULTS['faceScale'])):.2f}"
                 f" · {performance.summary()}")

    # 3. video
    effects = render_video(job, audio, cover, ass_path, out_path,
                 preset=settings.get("preset", "medium"),
                 format_name=format_name, settings=settings,
                 face_path=face_path, analysis=prepared.get("analysis"),
                 lyric_words=timeline[0],
                 vocal_stem=companions.get("vocals"), motion_seed=prepared["colour_seed"],
                 evidence=prepared.get("evidence"), direction=direction)
    try:
        usage_store().record(settings, effects)
    except (OSError, sqlite3.Error) as exc:
        log(job, f"Could not record render statistics: {exc}")
    out_path = job.pop("_published", out_path)
    log(job, f"Done: {out_path}")
    return out_path


def style_lyrics(tjson, ass_path, settings, seed, timeline=None):
    return lyrics_engine.transcript_to_ass(
        tjson, ass_path,
        colors={"accent": settings["accent"], "active": settings["active"],
                "inactive": settings["inactive"],
                "active_choices": settings.get("activeColors"), "seed": seed},
        font=settings["font"], size_mode=settings["sizeMode"],
        spacing=settings["spacing"], smart=settings["smartSize"],
        gap_break=settings["lineGap"], line_count=settings["lineCount"],
        lyric_position=settings["lyricPosition"], video_format=settings["format"],
        waveform=settings["waveform"], timeline=timeline)


def face_observations(job, prepared):
    audio, settings, companions = (prepared[k] for k in ("audio", "settings", "companions"))
    key = (settings.get("bpm"), settings.get("faceVocals"), companions.get("vocals"),
           settings.get("separateVocals"), settings.get("separationQuality"))
    existing = prepared.get("_face_observations")
    if existing is None or existing[0] != key:
        tempo = face_tempo(job, audio, settings)
        check_render_stop(job)
        vocals = evidence_for_visor(job, prepared)
        if vocals is None:
            vocals = face_vocals(job, audio, companions, settings)
        existing = prepared["_face_observations"] = (key, (tempo, vocals))
    return existing[1]


def evidence_for_visor(job, prepared):
    evidence = prepared.get("evidence")
    if not evidence or not prepared["settings"].get("faceVocals"):
        return None
    source = next((source for role in ("vocals", "backing-vocals")
                   for source in evidence["sources"].values() if source["role"] == role), None)
    if source is None:
        return None
    import numpy as np
    interval = 1e6 / face_audio.FRAME_RATE
    clock = np.arange(0, evidence["durationUs"], interval)
    levels = visual_automation.signal(evidence, source, "intensity", clock).tolist()
    strengths = visual_automation.signal(evidence, source, "activity", clock).tolist()
    log(job, f"Vocal movement: from shared musical evidence ({source['id']})")
    return face_audio.VocalTrack(levels, strengths, threshold=face_audio.STEM_THRESHOLD)


def face_tempo(job, audio, settings):
    """``(bpm, beat_phase, confidence)`` for the head bob.

    A manual BPM has no phase to go with it, so the beats are assumed to start
    with the track.
    """
    try:
        manual = float(settings.get("bpm") or 0)
    except (TypeError, ValueError):
        manual = 0
    if manual > 0:
        return max(40.0, min(manual, 240.0)), 0.0, 1.0
    if not FFMPEG:
        return None, 0.0, 0.0
    tempo, phase, confidence = video_effects.estimate_tempo(audio, FFMPEG)
    if not tempo:
        log(job, "Head bob: no tempo could be measured; the face will breathe")
        return None, 0.0, 0.0
    if confidence < face_expression.BEAT_FLOOR:
        log(job, f"Head bob: no steady beat found (confidence "
                 f"{confidence:.2f}); the face will breathe rather than nod")
    else:
        log(job, f"Head bob: {tempo:g} BPM, beats at {phase:.2f}s, "
                 f"confidence {confidence:.2f}")
    return tempo, phase, confidence


def face_vocals(job, audio, companions, settings):
    """Listen for vocals between reliably timed lyrics.

    A separated vocal is exact and is used whenever one sits beside the track.
    Without one the voice has to be picked out of the full mix by how fast the
    level fluctuates, which is a guess — a good enough one to move a mouth
    through a yodel, but it will occasionally mistake a busy instrument for a
    singer.
    """
    if not settings.get("faceVocals", True) or not FFMPEG:
        return None
    stem = companions.get("vocals") or vocal_stem_for(job, audio, settings)
    source = stem or audio
    track = face_audio.VocalTrack.measure(
        source, FFMPEG, isolated=bool(stem),
        threshold=face_audio.STEM_THRESHOLD if stem
        else face_audio.MIX_THRESHOLD)
    if not track:
        log(job, "Face: no audio could be read for vocal movement")
        return None
    heard = sum(end - start for start, end in track.segments(0.0, 1e9))
    if stem:
        log(job, f"Vocal movement: from the isolated vocal "
                 f"({heard:.0f}s of voice)")
    else:
        hint = separate.mix_fallback_hint(
            bool(settings.get("separateVocals", False)))
        log(job, f"Vocal movement: estimated from the full mix "
                 f"({heard:.0f}s of voice) — {hint}")
    return track


def vocal_stem_for(job, audio, settings):
    """Separate the voice from the track, if a separator is installed.

    Cached: separating costs far more than rendering, and re-rendering the
    same track with different colours should not pay for it again.
    """
    if not settings.get("separateVocals", False) or settings.get("lyricFree"):
        return None
    if automation_active(settings) and settings.get("stemMode", "automatic") != "automatic":
        return None
    if not separate.available():
        return None
    quality = settings.get("separationQuality", separate.FAST)
    cache_root = platform_support.cache_dir()
    try:
        set_state(job, stage="separating")
        path, reused = separate.separated_vocal(
            audio, os.path.join(cache_root, "vocals"),
            quality=quality,
            model_dir=os.path.join(cache_root, "models"),
            progress=lambda fraction, message: log(job, message))
    except separate.SeparationUnavailable as exc:
        log(job, f"Vocal separation unavailable: {exc}")
        return None
    except Exception as exc:                       # noqa: BLE001 - report it
        log(job, f"Vocal separation failed ({exc}); "
                 f"estimating the voice from the full mix instead")
        return None
    log(job, f"Isolated vocal: {os.path.basename(path)}"
             f"{' (reused)' if reused else ''}")
    if settings.get("keepVocalStem"):
        beside = os.path.splitext(audio)[0] + "_(Vocals).wav"
        if not os.path.exists(beside):
            try:
                import shutil

                shutil.copy2(path, beside)
                log(job, f"Kept the vocal beside the track: "
                         f"{os.path.basename(beside)}")
            except OSError as exc:
                log(job, f"Could not keep the vocal beside the track: {exc}")
    return path


def build_face_track(job, audio, transcript_json, face_path, settings,
                     format_name, tempo=None, beat_phase=0.0,
                     vocals=None, beat_confidence=1.0):
    """Write the face's .ass track.

    Returns ``(event_count, performance)``.
    """
    set_state(job, stage="face")
    words, _ = lyrics_engine.load_transcript(transcript_json)
    duration = audio_duration(audio) or (
        max((word["end"] for word in words), default=0.0) + 2.0)

    colour = settings.get("faceColor") or settings.get("accent") \
        or DEFAULTS["accent"]
    return face_render.write_face_ass(
        face_path, words, duration,
        colour=colour,
        video_format=format_name,
        placement=settings.get("facePlacement", DEFAULTS["facePlacement"]),
        scale=float(settings.get("faceScale", DEFAULTS["faceScale"])),
        glow=bool(settings.get("faceGlow", True)),
        blink_every=float(settings.get("faceBlink", DEFAULTS["faceBlink"])),
        dials=settings.get("faceDials"),
        style=settings.get("faceStyle", DEFAULTS["faceStyle"]),
        columns=int(settings.get("faceColumns", DEFAULTS["faceColumns"])),
        motion=(float(settings.get("faceMotion", DEFAULTS["faceMotion"]))
                * face_expression.resting_motion(
                    settings.get("faceExpression",
                                 DEFAULTS["faceExpression"]))),
        tempo=tempo, beat_phase=beat_phase, vocals=vocals,
        beat_confidence=beat_confidence, checkpoint=lambda: check_render_stop(job),
        expression=settings.get("faceExpression",
                                DEFAULTS["faceExpression"]))


def worker(job, settings):
    results, errors = [], []
    normalise_settings(settings)
    if settings.get("face"):
        log(job, "Face overlay on — the waveform equaliser is off for this run")
    lyr = settings.get("lyricsFile")
    if lyr:
        try:
            settings["_lyricTracks"] = lyrics_align.parse_lyric_sheet(lyr)
            log(job, f"Lyric sheet loaded: "
                     f"{len(settings['_lyricTracks'])} tracks")
        except Exception as e:
            log(job, f"WARNING: could not read lyric sheet: {e}")
    items = job["items"]
    for i, item in enumerate(items):
        set_state(job, itemIndex=i)
        try:
            results.append(process_item(job, item, settings))
        except Exception as e:
            log(job, f"ERROR ({os.path.basename(item['audio'])}): {e}")
            errors.append(str(e))
    set_state(job, stage="finished", progress=1.0,
              results=results, errors=errors,
              status="done" if not errors else
                     ("failed" if not results else "partial"))


def load_job_lyrics(job, settings):
    if settings.get("lyricsFile"):
        try:
            settings["_lyricTracks"] = lyrics_align.parse_lyric_sheet(settings["lyricsFile"])
        except (OSError, ValueError) as exc:
            log(job, f"Could not read the shared lyric sheet: {exc}")


def studio_settings(payload):
    settings = {key: payload.get(key, DEFAULTS.get(key)) for key in SETTING_KEYS}
    video_formats.get_video_format(settings["format"])
    settings["cover"] = payload.get("cover")
    settings["_visualOverride"] = payload.get("visualOverride") is True
    return settings


def studio_inputs(payload):
    requested = payload.get("tracks")
    if not isinstance(requested, list) or not requested:
        raise ValueError("Choose at least one audio file.")
    items, seen = [], set()
    for entry in requested:
        if not isinstance(entry, dict):
            raise ValueError("Each song requires its own file selection.")
        audio = entry.get("audio")
        project = entry.get("project")
        if not project and isinstance(audio, str):
            with PROJECT_IMPORTS_LOCK:
                project = PROJECT_IMPORTS.get(os.path.realpath(audio))
        if not project and isinstance(audio, str):
            nearby = Path(audio).parent / portable_project.MANIFEST
            if nearby.is_file():
                document = portable_project.read(nearby)
                expected = portable_project.location(nearby, document["assets"]["master"], document["mode"])
                if expected == Path(audio).resolve():
                    project = nearby
        restored, project_stems = {}, None
        if project:
            assets, restored, project_stems = portable_project.open_track(project)
            entry = {"face": bool(restored.get("face")), **assets,
                     **{key: value for key, value in entry.items() if value is not None}, "audio": assets["master"]}
            audio = entry["audio"]
        if not isinstance(audio, str) or not os.path.isfile(audio):
            raise ValueError("An audio file from the queue is no longer available.")
        audio = os.path.realpath(audio)
        if not audio.lower().endswith(track_assets.AUDIO_EXTS) or audio in seen:
            raise ValueError("Select each supported audio file once.")
        seen.add(audio)
        item = {"audio": audio, "settings": {"face": bool(entry.get("face"))}}
        if project:
            item.update(_project=True, _projectSettings={k: v for k, v in restored.items() if k in DEFAULTS or k in SETTING_KEYS},
                        _projectStems=project_stems)
        if isinstance(payload.get("recognise"), bool):
            item["recognise"] = payload["recognise"]
        if entry.get("lyricsText") is not None:
            text = entry["lyricsText"]
            if not isinstance(text, str) or len(text) > 16000:
                raise ValueError("Paste up to 16,000 characters of written lyrics.")
            item["lyricsText"] = text.strip()
        for field, extensions in (("lyrics", track_assets.LYRIC_EXTS),
                                  ("cover", track_assets.IMAGE_EXTS), ("vocals", track_assets.AUDIO_EXTS)):
            file = entry.get(field)
            if file:
                if (not isinstance(file, str) or not file.lower().endswith(extensions)
                        or not os.path.isfile(file)):
                    raise ValueError(f"{field.title()} is unavailable for {os.path.basename(audio)}.")
                if field == "cover":
                    item["settings"]["cover"] = file
                else:
                    item[field] = file
        items.append(item)
    return items


def studio_assets(audio):
    assets = track_assets.resolve_track_assets(audio)
    if os.path.isfile(audio):
        with PROJECT_IMPORTS_LOCK:
            manifest = PROJECT_IMPORTS.get(os.path.realpath(audio))
        nearby = Path(audio).parent / portable_project.MANIFEST
        if not manifest and nearby.is_file():
            manifest = nearby
        if manifest:
            rows, settings, _ = portable_project.open_track(manifest)
            if os.path.realpath(rows["master"]) == os.path.realpath(audio):
                assets.update({key: value for key, value in rows.items() if key != "master"})
                assets["face"] = bool(settings.get("face"))
    paste = performance_timing.read(performance_timing.sidecar(audio, ".written-lyrics.json"))
    if paste.get("text") and os.path.isfile(audio) and paste.get("audioSHA256") == performance_timing.identity(audio):
        assets["lyricsText"] = paste["text"]
    return assets


def studio_summary(prepared):
    settings = prepared["settings"]
    draft = prepared["draft"]
    timed = sum(value is not None for value in draft.edits.values()) if draft else 0
    plain = sum(value is None for value in draft.edits.values()) if draft else 0
    remaining = sum(str(index) not in draft.edits for index in draft.editable) if draft else 0
    return {"name": prepared["name"], "output": prepared["out_path"],
            "cover": "Neutral background" if prepared.get("defaultCover") else os.path.basename(prepared["cover"]),
            "lyrics": prepared["reference"], "duration": prepared["duration"],
            "format": settings["format"], "font": settings["font"],
            "size": settings["sizeMode"], "smartSize": settings["smartSize"],
            "theme": settings.get("effectColors") or [settings["accent"], settings["active"], settings["inactive"]],
            "motionControls": settings["motionControls"], "partyEffect": settings["partyEffect"],
            "lyricPalette": settings["lyricPalette"], "visualMode": settings["visualMode"],
            "extremeMode": settings["extremeMode"],
            "mode": "extreme" if settings["visualMode"] == "party" and settings["extremeMode"]
            else settings["visualMode"], "waveform": settings["waveform"],
            "face": bool(settings.get("face")), "vocals": bool(prepared["companions"].get("vocals")),
            "remaining": remaining, "timed": timed, "plain": plain,
            "performance": prepared.get("performance", {}).get("summary"),
            "acousticSources": [
                {"id": source["id"], "role": source["role"], "origin": source["origin"],
                 "file": os.path.basename(source["path"]), "features": sorted(source["features"]),
                 "events": sorted({row["kind"] for row in source["events"]})}
                for source in (prepared.get("evidence") or {}).get("sources", {}).values()],
            "acousticWarnings": (prepared.get("evidence") or {}).get("warnings", [])}


def prepare_studio_track(job, item, settings, folder):
    prepared = prepare_item(job, item, settings, workspace=folder)
    mix_path = os.path.join(folder, "mix.wav")
    set_state(job, stage="karaoke", progress=0.90)
    audio_visuals.decode_wav(prepared["audio"], mix_path, FFMPEG)
    prepared["mix"] = mix_path
    prepared["folder"] = folder
    prepared["artwork"] = prepare_cover(prepared["cover"], folder, settings["format"])
    draft = prepared["draft"]
    vocal_path = None
    if draft or prepared["settings"]["waveform"] != "off":
        vocal_path = preview_vocal(job, prepared["companions"].get("vocals"), folder)
    if vocal_path:
        prepared["vocalPreview"] = vocal_path
        prepared["vocalWave"] = audio_visuals.analyse(vocal_path, spectrum=False).waveform
    set_state(job, stage="karaoke", progress=0.96)
    prepared["analysis"] = analyse_track(mix_path, prepared["settings"], vocal_path)
    prepared["duration"] = prepared["analysis"].duration
    if draft:
        draft.duration = min(draft.duration, prepared["duration"])
    return prepared


def run_prepare_worker(request_file):
    directory = os.path.dirname(request_file)
    with open(request_file, encoding="utf-8") as handle:
        item, settings = json.load(handle)
    output = sys.stdout

    def report(event):
        print(json.dumps(event), file=output, flush=True)

    try:
        with contextlib.redirect_stdout(sys.stderr):
            track = prepare_studio_track({"log": [], "_report": report}, item, settings, directory)
        # Only the parent reads this file from its own private temporary directory.
        with open(os.path.join(directory, "prepared.bin"), "wb") as handle:
            pickle.dump(track, handle)
    except Exception as exc:
        report({"error": str(exc)})
        return 1
    return 0


def prepare_interruptibly(job, item, settings, folder):
    request = os.path.join(folder, "prepare.json")
    result = os.path.join(folder, "prepared.bin")
    lyric_sync.write_json(request, [item, settings])
    with open(os.path.join(folder, "worker.log"), "w+", encoding="utf-8") as diagnostics:
        with JOBS_LOCK:
            check_render_stop(job)
            worker = subprocess.Popen(
                [sys.executable, "-B", __file__, "--prepare-worker", request],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=diagnostics,
                text=True, start_new_session=os.name == "posix")
            job["_worker"] = worker
        error = None
        try:
            with worker.stdout:
                for line in worker.stdout:
                    try:
                        event = json.loads(line)
                    except ValueError:
                        log(job, line.rstrip())
                        continue
                    if not isinstance(event, dict):
                        continue
                    if "state" in event:
                        set_state(job, **event["state"])
                    if event.get("message"):
                        log(job, event["message"])
                    if "error" in event:
                        error = event["error"]
            worker.wait()
        finally:
            if worker.poll() is None:
                worker.kill()
                worker.wait()
            with JOBS_LOCK:
                job.pop("_worker", None)
        check_render_stop(job)
        if worker.returncode:
            diagnostics.seek(0)
            raise RuntimeError(error or diagnostics.read()[-500:] or "Preparation worker exited.")
    with open(result, "rb") as handle:
        return pickle.load(handle)


def track_state(job, index, state, **values):
    with JOBS_LOCK:
        previous = job["review"][index] or {}
        name = os.path.splitext(os.path.basename(job["items"][index]["audio"]))[0]
        job["review"][index] = {"name": name, **previous, "state": state, **values}


def studio_prepare(job, settings, indices=None):
    load_job_lyrics(job, settings)
    outputs = {os.path.normcase(os.path.realpath(item["out_path"])) for item in job["_prepared"].values()}
    directory = job["_folder"].name
    indices = range(len(job["items"])) if indices is None else indices
    stopped = False
    for index in indices:
        item = job["items"][index]
        try:
            check_render_stop(job)
            set_state(job, itemIndex=index, current=os.path.basename(item["audio"]), stage="queued", progress=0.0)
            track_state(job, index, "preparing", error=None)
            folder = os.path.join(directory, str(index))
            if os.path.isdir(folder):
                shutil.rmtree(folder)
            os.mkdir(folder)
            if job.get("_interruptible"):
                prepared = prepare_interruptibly(job, item, settings, folder)
            else:
                prepared = prepare_studio_track(job, item, settings, folder)
            destination = os.path.normcase(os.path.realpath(prepared["out_path"]))
            if destination in outputs:
                raise ValueError("Another song has the same output filename. Choose separate output folders.")
            outputs.add(destination)
            with JOBS_LOCK:
                job["_prepared"][index] = prepared
            track_state(job, index, "ready", **studio_summary(prepared), error=None)
        except RenderStopped:
            track_state(job, index, "queued")
            stopped = True
            break
        except Exception as exc:
            support_event("PREPARE.FAILED")
            log(job, f"ERROR ({os.path.basename(item['audio'])}): {exc}")
            track_state(job, index, "failedPrepare", error=str(exc))
    errors = [item["error"] for item in job["review"] if item and item.get("error")]
    status = "prepareCancelled" if stopped else ("review" if job["_prepared"] else "failed")
    set_state(job, stage="ready" if status == "review" else "finished", status=status,
              progress=1.0, preparing=False, errors=errors)


def project_presentation(prepared, words, lines):
    overlay = karaoke_timing.read_overlay(prepared["audio"])
    if overlay:
        projected = karaoke_timing.project_timeline(words, lines, overlay, prepared["duration"])
        if projected[0] is not words or not prepared.get("generatedTimeline"):
            return projected
    if prepared.get("performance"):
        return performance_timing.presentation(words, lines, prepared["settings"].get("karaokePresentation") or "adaptive")
    return words, lines


def use_timing_source(prepared, source):
    observed = source == "observation" and "observationDraft" in prepared
    prepared["draft"] = prepared["observationDraft" if observed else "performanceDraft"]
    prepared["timingSource"] = "observation" if observed else "performance"
    prepared["generatedTimeline"] = not observed


def studio_track(prepared, selected=None):
    draft, settings = prepared["draft"], prepared["settings"]
    if draft:
        words, lines = draft.resolved()
    else:
        words, lines = lyrics_engine.load_transcript(prepared["transcript"])
    source_words = words
    overlay = karaoke_timing.read_overlay(prepared["audio"])
    words, lines = project_presentation(prepared, words, lines)
    numbers = {id(word): index for index, word in enumerate(words)}
    layout, _, active_size, inactive_size, gap = lyrics_engine.display_layout(
        words, lines, size_mode=settings["sizeMode"], spacing=settings["spacing"],
        smart=settings["smartSize"], gap_break=settings["lineGap"], video_format=settings["format"])
    baseline = lyrics_engine.reading_baseline(
        video_formats.get_video_format(settings["format"]), active_size, settings["waveform"])
    return {"words": words, "sourceWords": source_words if words is not source_words else None,
            "karaokeMode": overlay["mode"] if overlay and not prepared.get("generatedTimeline") else
            settings.get("karaokePresentation") or ("adaptive" if prepared.get("performance") else "word"),
            "analysisReport": prepared.get("performance", {}).get("report"),
            "rawTranscript": prepared.get("rawTranscript"),
            "generatedTimeline": prepared.get("generatedTimeline", False),
            "canCompareSource": "observationDraft" in prepared,
            "timingSource": prepared.get("timingSource"),
            "lines": [[numbers[id(word)] for word in line["words"]]
                                      for line in layout],
            "lyricWindows": audio_visuals.lyric_windows(words),
            "equaliserColours": audio_visuals.equaliser_palette(settings),
            "focus": draft.focus(selected) if draft else None,
            "pendingWord": draft.pending() if draft else None, "canEditWords": draft is not None,
            "summary": studio_summary(prepared), "vocalPreview": bool(prepared.get("vocalPreview")),
            "vocalSource": prepared["companions"].get("vocals"),
            "activeSize": active_size, "inactiveSize": inactive_size, "gap": gap, "baseline": baseline,
            "settings": {key: settings.get(key) for key in SETTING_KEYS}}


def cut_media(source, target, start, duration):
    result = subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-ss", str(start), "-i", str(source),
         "-t", str(duration), "-vn", "-c:a", "pcm_s16le", str(target)],
        capture_output=True, timeout=30)
    if result.returncode:
        raise RuntimeError("Could not read the selected audio excerpt.")


def studio_gpu_preview(prepared, words, lines, position, renderer, *, portable=False):
    settings = prepared["settings"]
    if renderer == "compatibility":
        return {"fallback": "Compatibility preview selected."}
    if reason := render_composition.incompatible(settings, prepared["duration"]):
        return {"fallback": reason}
    cli = render_composition.portable_executable() if portable else None
    if portable:
        if not cli:
            return {"fallback": "The portable preview renderer is unavailable. Use Render Preview for a proof."}
        probe = render_composition.renderer_probe(cli, "webgpu", os.environ.get("PROTOKE_GPU_ADAPTER"),
                                                   os.environ.get("PROTOKE_GPU_SOFTWARE"))
        if not probe.get("persistentPreview"):
            return {"fallback": probe.get("problem") or "This installation cannot open a live preview."}
    folder = tempfile.mkdtemp(prefix="gpu-preview-", dir=prepared["folder"])
    try:
        job = {"log": []}
        geometry = settings["format"]
        profile = ({"width": 540, "height": 960} if geometry == "portrait"
                   else {"width": 960, "height": 540})
        transcript = os.path.join(folder, "preview.words.json")
        lyric_sync.write_json(transcript, {"lines": [{"words": line} for line in lines]}
                              if lines is not None else words)
        projected = project_presentation(prepared, words, lines)
        lyrics = os.path.join(folder, "lyrics.ass")
        direction = direction_for(job, prepared, settings)
        style_lyrics(transcript, lyrics, directed_style(settings, direction), prepared["colour_seed"], timeline=projected)
        audio = prepared["audio"]
        face = None
        if settings.get("face"):
            old = prepared.get("_preview_face")
            # Colour, expression and manual timing can change the drawings.
            # Acoustic observations remain keyed to audio and analysis inputs.
            identity = hashlib.sha256(json.dumps([words, settings], sort_keys=True).encode()).hexdigest()
            if old and old[0] == identity and os.path.isfile(old[1]):
                face = os.path.join(folder, "visor.ass")
                shutil.copyfile(old[1], face)
            else:
                face = os.path.join(folder, "visor.ass")
                (tempo, phase, confidence), vocals = face_observations(job, prepared)
                build_face_track(job, audio, transcript, face, settings, geometry, tempo=tempo,
                                 beat_phase=phase, beat_confidence=confidence, vocals=vocals)
            prepared["_preview_face"] = (identity, face)
        equaliser = None
        if settings.get("waveform", "off") != "off" and prepared.get("analysis") is not None:
            equaliser = os.path.join(folder, "equaliser.ass")
            # Generate at the export composition size. libass scales the track at preview time.
            audio_visuals.write_equaliser(equaliser, prepared["analysis"],
                                          video_formats.get_video_format(geometry), settings, projected[0])
        artwork_path = prepare_cover(prepared["cover"], folder, geometry, profile)
        result = render_composition.recipe(profile, prepared["duration"], artwork_path, lyrics, face, equaliser,
                                           words=projected[0], settings=settings, evidence=prepared.get("evidence"),
                                           analysis=prepared.get("analysis"), direction=direction)
    except Exception:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    old_folder = prepared.get("_native_preview")
    prepared["_native_preview"] = folder
    if old_folder:
        shutil.rmtree(old_folder, ignore_errors=True)
    support_event("PREVIEW.OPENED", renderer="webgpu" if portable else render_composition.selected_renderer()[0])
    if portable:
        composition = os.path.join(folder, "composition.json")
        lyric_sync.write_json(composition, result)
        return {"recipe": composition, "executable": cli, "duration": result["duration"],
                "width": result["width"], "height": result["height"],
                "intensity": result.get("automationIntensity", 1),
                "software": (probe.get("renderer") or {}).get("software") is True}
    return {"composition": result, "audio": audio, "position": position}


def studio_clip(prepared, words, lines, position, *, portable_fallback=False):
    """Render a short, low-resolution proof without changing saved timings."""
    settings = prepared["settings"]
    audio = prepared.get("audio")
    if audio and settings.get("renderer") != "compatibility" and (
            render_composition.selected_renderer()[0] == "webgpu"
            or portable_fallback and render_composition.portable_executable()):
        proof = studio_gpu_preview(prepared, words, lines, position, renderer=settings.get("renderer"))
        if "composition" in proof:
            return studio_portable_clip(prepared, proof)
        if automation_active(settings) or settings.get("renderer") == "native":
            raise RuntimeError(proof["fallback"])
    if audio:
        words, lines = project_presentation(prepared, words, lines)
    duration = prepared["duration"]
    start = min(max(0.0, position - 1.0), max(0.0, duration - 4.0))
    length = min(4.0, duration - start)
    if length <= 0:
        raise ValueError("The track has no playable audio.")
    preview_job = {"log": []}
    target = os.path.join(prepared["folder"], "preview.mp4")
    with tempfile.TemporaryDirectory(prefix="clip-", dir=prepared["folder"]) as directory:
        mix = os.path.join(directory, "mix.wav")
        cut_media(prepared["mix"], mix, start, length)
        transcript = os.path.join(directory, "proof.json")
        lyric_sync.write_json(transcript, {"lines": [{"words": line} for line in lines]}
                              if lines is not None else words)
        styled = os.path.join(directory, "lyrics.ass")
        style_lyrics(transcript, styled, settings, prepared["colour_seed"])
        with open(styled, encoding="utf-8") as handle:
            document = lyrics_engine.ass_excerpt(handle.read(), start, length)
        with open(styled, "w", encoding="utf-8") as handle:
            handle.write(document)

        visible_words = [dict(word, start=max(0.0, word["start"] - start),
                              end=min(length, word["end"] - start))
                         for word in words if word["end"] > start and word["start"] < start + length]
        for word in visible_words:
            if "acousticPhones" in word:
                word["acousticPhones"] = [dict(phone, start=max(0.0, phone["start"] - start),
                                               end=min(length, phone["end"] - start))
                                           for phone in word["acousticPhones"]
                                           if phone["end"] > start and phone["start"] < start + length]
        face = None
        if settings["face"]:
            lyric_sync.write_json(transcript, {"lines": [{"words": visible_words}]})
            voice = None
            if settings["faceVocals"]:
                stem = prepared["companions"].get("vocals")
                source = mix
                if stem:
                    source = os.path.join(directory, "voice.wav")
                    cut_media(stem, source, start, length)
                voice = face_audio.VocalTrack.measure(
                    source, FFMPEG, isolated=bool(stem),
                    threshold=face_audio.STEM_THRESHOLD if stem else face_audio.MIX_THRESHOLD)
            face = os.path.join(directory, "face.ass")
            build_face_track(preview_job, mix, transcript, face, settings, settings["format"],
                             vocals=voice)
        profile = ({"width": 360, "height": 640} if settings["format"] == "portrait"
                   else {"width": 640, "height": 360})
        output = os.path.join(directory, "preview.mp4")
        analysis = audio_visuals.excerpt(prepared["analysis"], start, length)
        render_video(preview_job, mix, prepared["artwork"], styled, output,
                     preset="ultrafast", settings=settings, format_name=settings["format"],
                     face_path=face, analysis=analysis, profile=profile,
                     lyric_words=visible_words, motion_seed=prepared["colour_seed"], allow_native=False)
        os.replace(output, target)
    return target


def studio_portable_clip(prepared, proof):
    document = proof["composition"]
    rate = document["frameRate"]
    numerator = rate["numerator"]
    denominator = rate["denominator"] * 1_000_000
    total = (document["duration"] * numerator + denominator - 1) // denominator
    count = min(total, max(1, round(4 * numerator / rate["denominator"])))
    first = max(0, min(int((proof["position"] - 1) * numerator / rate["denominator"]), total - count))
    target = os.path.join(prepared["folder"], "preview.mp4")
    with tempfile.TemporaryDirectory(prefix="portable-clip-", dir=prepared["folder"]) as directory:
        staged = os.path.join(directory, "clip.mp4")
        scene = os.path.join(directory, "composition.json")
        lyric_sync.write_json(scene, document)
        render_portable_video({"log": []}, render_composition.portable_executable(), scene, document,
                              proof["audio"], staged, None, preview=(first, count))
        os.replace(staged, target)
    return target



def studio_render(job, plan):
    results = list(job["results"])
    stopped = False
    for index, policy in plan:
        prepared = job["_prepared"][index]
        try:
            check_render_stop(job)
            if policy == "skip":
                track_state(job, index, "skipped", error=None)
                continue
            set_state(job, current=prepared["name"], itemIndex=index, progress=0)
            track_state(job, index, "exporting", error=None)
            job["_output_policy"] = policy
            output = render_item(job, prepared)
            results.append(output)
            support_event("ENCODE.COMPLETED")
            track_state(job, index, "exported", output=output, error=None)
            set_state(job, results=list(results))
        except RenderStopped:
            track_state(job, index, "ready")
            stopped = True
            break
        except Exception as exc:
            if job["_cancel"].is_set():
                track_state(job, index, "ready")
                stopped = True
                break
            support_event("RENDER.FAILED")
            log(job, f"ERROR ({prepared['name']}): {exc}")
            track_state(job, index, "failedRender", error=str(exc))
    if stopped:
        support_event("ENCODE.CANCELLED")
        log(job, "Render stopped. Completed videos were kept.")
    errors = [item["error"] for item in job["review"] if item and item.get("error")]
    set_state(job, stage="finished", progress=1.0, results=results, errors=errors,
              rendering=False, status="cancelled" if stopped else
              ("done" if not errors else ("partial" if results else "failed")))


def studio_render_plan(job, payload):
    protected = payload.get("protectOutputs") is True
    choices = payload.get("outputs", {})
    if not isinstance(choices, dict):
        raise ValueError("Choose how to handle existing outputs.")
    failed_only = payload.get("retryFailed") is True
    plan = []
    for index, item in job["_prepared"].items():
        state = job["review"][index].get("state")
        if state in ("exported", "skipped") or (failed_only and state != "failedRender"):
            continue
        if state == "failedRender" and not failed_only:
            continue
        choice = choices.get(str(index), "protect" if protected else "replace")
        if choice not in ("protect", "replace", "keep", "skip"):
            raise ValueError("Unknown export conflict choice.")
        if choice == "protect" and os.path.lexists(item["out_path"]):
            raise ValueError(f"{os.path.basename(item['out_path'])} already exists. Choose how to handle it.")
        plan.append((index, choice))
    if not plan:
        raise ValueError("There are no songs ready to export.")
    return plan


# ------------------------------------------------------------------ file pickers

def scan_audio_folder(folder):
    """Import a project master or scan a normal media directory."""
    manifest = Path(folder) / portable_project.MANIFEST
    if manifest.is_file():
        assets, _, _ = portable_project.open_track(manifest)
        with PROJECT_IMPORTS_LOCK:
            PROJECT_IMPORTS[os.path.realpath(assets["master"])] = str(manifest.resolve())
            if len(PROJECT_IMPORTS) > 64:
                PROJECT_IMPORTS.pop(next(iter(PROJECT_IMPORTS)))
        if DIAGNOSTICS is not None:
            DIAGNOSTICS.remember_project(manifest)
        return [assets["master"]]
    return track_assets.scan_audio_tree(folder)


def pick(kind):
    """Native file chooser for the browser UI, on whichever platform."""
    return platform_support.pick(kind, scan_audio_tree=scan_audio_folder)


# ------------------------------------------------------------------ HTTP server

class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):  # silence request logging
        pass

    def _authorised(self):
        supplied = self.headers.get("X-Protoke-Token", "")
        if not supplied:
            supplied = parse_qs(urlparse(self.path).query).get("token", [""])[0]
        return secrets.compare_digest(supplied, SERVER_TOKEN)

    def _require_auth(self):
        if self._authorised():
            return True
        self._send(403, {"error": "This request did not come from the active local app."})
        return False

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            if not self._require_auth():
                return
            with open(os.path.join(HERE, "index.html"), "rb") as f:
                self._send(200, f.read(), "text/html; charset=utf-8")
        elif parsed.path.startswith("/api/"):
            if not self._require_auth():
                return
            if parsed.path.startswith("/api/status/"):
                jid = parsed.path.rsplit("/", 1)[1]
                with JOBS_LOCK:
                    job = JOBS.get(jid)
                    state = {key: value for key, value in job.items() if not key.startswith("_")} if job else None
                self._send(200 if state else 404, state or {"error": "unknown job"})
            elif parsed.path.startswith("/api/studio/"):
                self.studio_get(parsed.path)
            elif parsed.path == "/api/stats":
                try:
                    self._send(200, usage_store().snapshot())
                except (OSError, sqlite3.Error) as exc:
                    self._send(500, {"error": f"Could not read render statistics: {exc}"})
            elif parsed.path == "/api/diagnostics":
                if DIAGNOSTICS is None:
                    self._send(503, {"error": "The local diagnostics folder is unavailable."})
                else:
                    self._send(200, diagnostic_snapshot())
            elif parsed.path == "/api/render-capabilities":
                self._send(200, render_composition.capabilities())
            elif parsed.path == "/api/defaults":
                self._send(200, {
                    **DEFAULTS,
                    "formats": video_formats.VIDEO_FORMATS,
                    "motionDefaults": MOTION_DEFAULTS,
                    "motionOptions": party_motion.EFFECT_LABELS,
                    "automationPresets": visual_automation.PRESETS,
                    "engines": transcribe.probe(),
                    "separators": separate.probe(),
                    "facePlacements": list(face_render.PLACEMENTS),
                    "facePlacementRatios": face_render.PLACEMENTS,
                    "faceStyles": list(face_render.STYLES),
                    "faceExpressions": face_presets.catalogue(),
                    "faceDials": {"eye": face_presets.EYE_DIALS,
                                  "mouth": face_presets.MOUTH_DIALS,
                                  "face": face_presets.FACE_DIALS},
                    "fonts": platform_support.font_choices(),
                    "ffmpeg": bool(FFMPEG),
                    "ffmpegHint": platform_support.ffmpeg_install_hint(),
                })
            else:
                self._send(404, {"error": "not found"})
        else:
            self._send(404, {"error": "not found"})

    def do_HEAD(self):
        parsed = urlparse(self.path)
        if not parsed.path.startswith("/api/studio/"):
            self.send_error(404)
        elif self._require_auth():
            self.studio_get(parsed.path, head=True)

    def studio_get(self, path, head=False):
        parts = path.split("/")
        try:
            if len(parts) != 6:
                raise KeyError
            job = JOBS[parts[3]]
            with JOBS_LOCK:
                prepared = job["_prepared"][int(parts[4])]
                kind = parts[5]
                if kind == "track" and not head:
                    info = studio_track(prepared)
                    info["visuals"] = prepared["analysis"].preview()
                    info["visuals"]["vocalWave"] = prepared.get("vocalWave")
                else:
                    info = None
        except (KeyError, ValueError):
            self._send(404, {"error": "Prepared track is unavailable."})
            return
        if info is not None:
            self._send(200, info)
            return
        media = {"audio": prepared["mix"], "art": prepared["artwork"],
                 "vocals": prepared.get("vocalPreview"), "preview": prepared.get("clip")}
        if not media.get(kind):
            self._send(404, {"error": "Preview media is unavailable."})
            return
        self.send_media(media[kind], head=head)

    def send_media(self, path, head=False):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        range_header = self.headers.get("Range")
        if range_header:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", range_header)
            if match:
                low, high = match.groups()
                if low:
                    start = int(low)
                    end = min(end, int(high)) if high else end
                elif high:
                    start = max(0, size - int(high))
            if not match or not (low or high) or start > end:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        self.send_response(206 if range_header else 200)
        ctype = mimetypes.guess_type(path)[0] or "application/octet-stream"
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "private, max-age=3600")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        if range_header:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if head:
            return
        try:
            with open(path, "rb") as media:
                media.seek(start)
                remaining = end - start + 1
                while remaining:
                    data = media.read(min(remaining, 65536))
                    if not data:
                        break
                    self.wfile.write(data)
                    remaining -= len(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def studio_post(self, payload):
        try:
            action = self.path.rsplit("/", 1)[-1]
            if action == "component-status":
                self._send(200, {name: components.status(name) for name in components.SETUP})
                return
            if action == "component-setup":
                if payload.get("confirmed") is not True:
                    raise ValueError("Confirm the component setup first.")
                self._send(200, components.start(str(payload.get("component"))))
                return
            if action == "ipa-status":
                self._send(200, ipa_model.status())
                return
            if action == "ipa-install":
                if payload.get("confirmed") is not True:
                    raise ValueError("Confirm the speech-model download first.")
                self._send(200, ipa_model.install())
                return
            if action == "acoustic-cache":
                if payload.get("clear") is True:
                    with JOBS_LOCK:
                        if any(job.get("status") == "running" for job in JOBS.values()):
                            raise ValueError("Wait for the current preparation or export before clearing evidence.")
                        stem_evidence.clear_cache(evidence_cache())
                self._send(200, stem_evidence.cache_usage(evidence_cache()))
                return
            if action in ("prepare", "look-clip") and not FFMPEG:
                raise ValueError("Install FFmpeg with subtitle support first.")
            if action == "look-clip":
                self._send(200, {"jobId": self.create_look_clip(payload)})
                return
            if action == "prepare":
                settings = studio_settings(payload)
                items = studio_inputs(payload)
                jid = uuid.uuid4().hex
                job = {"id": jid, "status": "running", "stage": "queued",
                       "progress": 0.0, "current": "", "itemIndex": 0, "preparing": True,
                       "items": items, "log": [], "results": [], "errors": [],
                       "review": [None] * len(items), "_prepared": {}, "_settings": settings,
                       "_interruptible": payload.get("interruptible") is True,
                       "_cancel": threading.Event(),
                       "_folder": tempfile.TemporaryDirectory(prefix="protoke-studio-")}
                for index in range(len(items)):
                    track_state(job, index, "queued")
                with JOBS_LOCK:
                    JOBS[jid] = job
                threading.Thread(target=studio_prepare, args=(job, settings), daemon=True).start()
                self._send(200, {"jobId": jid})
                return

            info = None
            clip = None
            gpu_preview = False
            project_options = None
            discard = None
            worker = None
            with JOBS_LOCK:
                job = JOBS.get(payload.get("jobId"))
                if not job or "_prepared" not in job:
                    raise ValueError("This queue is unavailable.")
                running = job["status"] == "running"
                if action == "cancel":
                    if running and not job.get("cancelRequested"):
                        stop_studio_render(job)
                    info = {"jobId": job["id"]}
                elif running:
                    raise ValueError("This queue is still running.")
                elif action in ("automation", "automation-save", "automation-preset", "automation-curve",
                                "automation-defaults", "automation-state"):
                    track = job["_prepared"].get(payload.get("track"))
                    if track is None:
                        raise ValueError("Choose a prepared song.")
                    evidence = track.get("evidence")
                    settings = track["settings"]
                    if action == "automation-state":
                        info = {key: settings[key] for key in AUTOMATION_KEYS}
                    elif action == "automation-defaults":
                        info = {"routes": visual_automation.preset_routes(settings["automationPreset"])}
                    elif action == "automation-curve":
                        if not evidence:
                            raise ValueError("Prepare musical evidence for this song first.")
                        edited = visual_automation.sanitise(payload.get("route"))
                        if not edited:
                            raise ValueError("Choose a valid source and destination.")
                        info = visual_automation.inspect_curve(evidence, edited)
                    else:
                        candidate = dict(settings)
                        for name in ("automationIntensity", "automationRoutes"):
                            if name in payload:
                                candidate[name] = payload[name]
                        normalise_settings(candidate)
                        patch = None
                        if action == "automation" or "automationRoutes" in payload:
                            if not evidence:
                                raise ValueError("Prepare a musical preset before editing routes.")
                            signals, targets, missing = visual_automation.compile_routes(evidence, candidate)
                            patch = {"signals": signals, "routes": {layer: sorted(routes, key=lambda route: route["priority"])
                                                                    for layer, routes in targets.items()},
                                     "unavailable": missing}
                        if action == "automation-preset":
                            usage_store().save_preset(payload.get("name"), settings=candidate)
                        settings.update(candidate)
                        if action == "automation-save":
                            lyric_sync.write_json(performance_timing.sidecar(track["audio"], ".visual.json"),
                                                  {"version": 1, "masterSHA256": stem_evidence.identity(track["audio"]),
                                                   "settings": {key: settings.get(key) for key in AUTOMATION_KEYS}})
                        info = {"settings": {key: settings[key] for key in AUTOMATION_KEYS}, "patch": patch}
                elif action == "director":
                    track = job["_prepared"].get(payload.get("track"))
                    if track is None:
                        raise ValueError("Choose a prepared song.")
                    candidate = dict(track["settings"])
                    for name in DIRECTOR_KEYS:
                        if name in payload:
                            candidate[name] = payload[name]
                    if payload.get("regenerate") is True:
                        candidate["director"] = True
                        candidate["directorSeed"] = secrets.randbelow(2 ** 31 - 1) + 1
                    normalise_settings(candidate)
                    track["settings"].update({key: candidate[key] for key in DIRECTOR_KEYS})
                    direction = direction_for({"log": []}, track, track["settings"])
                    info = {"settings": {key: track["settings"][key] for key in AUTOMATION_KEYS},
                            "plan": director.summary(direction["plan"]) if direction else None,
                            "scenes": [{k: scene[k] for k in ("start", "end", "label", "role", "motif", "camera")}
                                       for scene in direction["plan"]["scenes"]] if direction else []}
                elif action == "automation-switch":
                    track = job["_prepared"].get(payload.get("track"))
                    name = payload.get("preset")
                    if track is None or name not in visual_automation.PRESETS:
                        raise ValueError("Choose a prepared song and a musical preset.")
                    if name != "off" and not track.get("evidence"):
                        raise ValueError("Prepare musical evidence for this song in Look first.")
                    track["settings"].update(automationPreset=name, automationRoutes=None)
                    info = {"settings": {key: track["settings"][key] for key in AUTOMATION_KEYS}}
                elif action == "project-save":
                    project_track = job["_prepared"].get(payload.get("track"))
                    if project_track is None:
                        raise ValueError("Choose a prepared song.")
                    destination = payload.get("destination")
                    if not isinstance(destination, str) or not destination:
                        raise ValueError("Choose a new project folder.")
                    project_options = (destination, project_track, {
                        k: v for k, v in project_track["settings"].items() if k in DEFAULTS or k in SETTING_KEYS})
                elif action == "presentation":
                    mode = payload.get("mode")
                    track = job["_prepared"].get(payload.get("track"))
                    if track is None or mode not in performance_timing.MODES:
                        raise ValueError("Choose a karaoke presentation for this song.")
                    performance_timing.save_preferences(track["audio"], presentation=mode)
                    track["settings"]["karaokePresentation"] = mode
                    info = studio_track(track, payload.get("word"))
                elif action == "timing-source":
                    source = payload.get("source")
                    index = payload.get("track")
                    track = job["_prepared"].get(index)
                    if track is None or "observationDraft" not in track or source not in ("performance", "observation"):
                        raise ValueError("There is no alternate timeline for this song.")
                    performance_timing.save_preferences(track["audio"], source=source)
                    use_timing_source(track, source)
                    info = studio_track(track)
                    job["review"][index] = {**info["summary"], "state": job["review"][index]["state"]}
                elif action == "retry-prepare":
                    requested = payload.get("track")
                    indices = [index for index, row in enumerate(job["review"])
                               if row and row.get("state") in ("queued", "failedPrepare")
                               and (requested is None or index == requested)]
                    if not indices:
                        raise ValueError("There are no songs to prepare again.")
                    if payload.get("cover"):
                        cover = payload["cover"]
                        if len(indices) != 1 or not isinstance(cover, str) or not os.path.isfile(cover):
                            raise ValueError("Choose replacement artwork for one song.")
                        job["items"][indices[0]]["settings"]["cover"] = cover
                    active_settings = dict(job["_settings"])
                    for key in ("engine", "mwCmd", "reuseJson"):
                        if key in payload:
                            active_settings[key] = payload[key]
                    job.update(status="running", stage="queued", progress=0.0, preparing=True,
                               cancelRequested=False, _cancel=threading.Event())
                    worker = (studio_prepare, (job, active_settings, indices))
                elif action == "discard":
                    job.update(status="discarded", stage="finished")
                    job["_prepared"].clear()
                    JOBS.pop(job["id"], None)
                    discard = job["_folder"]
                elif action == "render":
                    plan = studio_render_plan(job, payload)
                    if payload.get("renderer") in ("automatic", "native", "compatibility"):
                        for index, _ in plan:
                            job["_prepared"][index]["settings"]["renderer"] = payload["renderer"]
                    if payload.get("automationIntensity") is not None:
                        index = payload.get("track")
                        if index in job["_prepared"]:
                            job["_prepared"][index]["settings"]["automationIntensity"] = visual_automation.number(
                                payload["automationIntensity"], 1, 0, 1.5)
                    job.update(status="running", stage="queued", progress=0.0, rendering=True,
                               cancelRequested=False, _cancel=threading.Event())
                    worker = (studio_render, (job, plan))
                elif action in ("word", "word-focus"):
                    index = payload.get("track")
                    prepared = job["_prepared"].get(index)
                    if not prepared or not prepared["draft"]:
                        raise ValueError("This track has no manual timing queue.")
                    draft = prepared["draft"]
                    word = payload.get("word")
                    if action == "word-focus":
                        draft.check_index(word, revisit=True)
                        info = studio_track(prepared, word)
                    else:
                        times = None if payload.get("leaveUntimed") is True else (
                            payload.get("start"), payload.get("end"))
                        draft.save(word, times, revisit=payload.get("revisit") is True)
                        info = studio_track(prepared, word if payload.get("keepSelection") is True else None)
                        job["review"][index] = {**info["summary"],
                                                "state": job["review"][index]["state"]}
                elif action in ("clip", "gpu-preview", "portable-preview"):
                    prepared = job["_prepared"].get(payload.get("track"))
                    position = payload.get("position")
                    if (not prepared or not isinstance(position, (int, float))
                            or not 0 <= position <= prepared["duration"]):
                        raise ValueError("Choose a valid preview position.")
                    draft = prepared["draft"]
                    if draft:
                        tentative = ((payload["word"], payload.get("start"), payload.get("end"))
                                     if payload.get("word") is not None else None)
                        words, lines = draft.resolved(tentative, revisit=payload.get("revisit") is True)
                    else:
                        words, lines = lyrics_engine.load_transcript(prepared["transcript"])
                    if payload.get("automationIntensity") is not None:
                        prepared["settings"]["automationIntensity"] = visual_automation.number(payload["automationIntensity"], 1, 0, 1.5)
                    clip = (prepared, words, lines, position)
                    gpu_preview = action != "clip"
                else:
                    raise ValueError("Unknown studio action.")
            if project_options is not None:
                project_file = portable_project.create(*project_options,
                    packed=payload.get("referenceMedia") is not True,
                    include_evidence=payload.get("includeEvidence") is True, ffprobe=FFPROBE)
                if DIAGNOSTICS is not None:
                    DIAGNOSTICS.remember_project(project_file)
                info = {"manifest": str(project_file)}
            elif clip is not None:
                if gpu_preview:
                    info = studio_gpu_preview(*clip, renderer=payload.get("renderer"),
                                              portable=action == "portable-preview")
                else:
                    prepared["clip"] = studio_clip(*clip, portable_fallback=payload.get("portableFallback") is True)
                    info = {"preview": True}
            elif discard is not None:
                discard.cleanup()
                info = {"discarded": True}
            elif worker is not None:
                threading.Thread(target=worker[0], args=worker[1], daemon=True).start()
            self._send(200, info if info is not None else {"jobId": job["id"]})
        except (ValueError, TypeError, OSError, RuntimeError, subprocess.TimeoutExpired, sqlite3.Error) as exc:
            self._send(400, {"error": str(exc)})

    def create_look_clip(self, payload):
        settings = studio_settings(payload)
        item, = studio_inputs(payload)
        settings = normalise_settings({**settings, **item["settings"]})
        audio = item["audio"]
        companions = track_assets.resolve_track_assets(audio)
        cover = settings.get("cover") or companions["cover"]
        if settings.get("extremeMode") and payload.get("previewStrobe") is not True:
            settings["extremeMode"] = False
        length = audio_duration(audio) or 0
        if length <= 0:
            raise ValueError("The track has no playable audio.")
        position = min(max(0, float(payload.get("position", 0))), max(0, length - 4))
        folder = tempfile.TemporaryDirectory(prefix="protoke-look-")
        try:
            cover = cover or neutral_artwork(folder.name)
            mix = os.path.join(folder.name, "mix.wav")
            cut_media(audio, mix, position, min(length - position, 4))
            analysis = analyse_track(mix, settings)
            prepared = {"folder": folder.name, "mix": mix, "artwork": cover, "settings": settings,
                        "duration": analysis.duration, "analysis": analysis, "colour_seed": 1,
                        "companions": {}}
            transcript = transcribe.existing_transcript(audio)
            if transcript:
                words, lines = lyrics_engine.load_transcript(transcript)
                visible = {id(word): dict(word, start=max(0.0, word["start"] - position),
                                          end=min(analysis.duration, word["end"] - position))
                           for word in words if word["start"] < position + analysis.duration
                           and word["end"] > position}
                words = list(visible.values())
                if lines is not None:
                    lines = [[visible[id(word)] for word in line if id(word) in visible] for line in lines]
                    lines = [line for line in lines if line]
            else:
                words, lines = [], None
            prepared["clip"] = studio_clip(prepared, words, lines, 0)
        except Exception:
            folder.cleanup()
            raise
        jid = "look-" + uuid.uuid4().hex
        with JOBS_LOCK:
            JOBS[jid] = {"id": jid, "status": "preview", "_prepared": {0: prepared}, "_folder": folder}
        return jid

    def diagnostic_post(self, payload):
        global DIAGNOSTIC_FIXTURE_RESULT
        if DIAGNOSTICS is None:
            self._send(503, {"error": "The local diagnostics folder is unavailable."})
            return
        try:
            if self.path == "/api/diagnostics/save":
                path = payload.get("path")
                if not isinstance(path, str) or not path:
                    raise ValueError("Choose where to save the diagnostic bundle.")
                DIAGNOSTICS.save(payload.get("snapshot"), path,
                    description=payload.get("description") if payload.get("confirmedDescription") is True
                    and isinstance(payload.get("description"), dict) else None)
                self._send(200, {"saved": True})
            elif self.path == "/api/diagnostics/recover":
                folder = DIAGNOSTICS.recent_project()
                self._send(200, {"paths": scan_audio_folder(folder) if folder else []})
            elif self.path == "/api/diagnostics/event" and payload.get("code") == "PREVIEW.RENDER_FAILED":
                render_composition.renderer_probe.cache_clear()
                support_event("PREVIEW.RENDER_FAILED")
                self._send(200, {"recorded": True})
            elif self.path == "/api/diagnostics/fixture":
                if not DIAGNOSTIC_FIXTURE_LOCK.acquire(blocking=False):
                    self._send(409, {"error": "The built-in checks are already running."})
                    return
                try:
                    backend, cli = render_composition.selected_renderer()
                    DIAGNOSTIC_FIXTURE_RESULT = diagnostic_fixture.run(cli, backend, FFMPEG, FFPROBE)
                    if "failed" in DIAGNOSTIC_FIXTURE_RESULT.values():
                        support_event("FIXTURE.FAILED")
                finally:
                    DIAGNOSTIC_FIXTURE_LOCK.release()
                self._send(200, diagnostic_snapshot())
            else:
                self._send(404, {"error": "Unknown diagnostics operation."})
        except (ValueError, OSError) as exc:
            self._send(400, {"error": str(exc)})

    def do_POST(self):
        if not self._require_auth():
            return
        try:
            n = int(self.headers.get("Content-Length", 0))
        except ValueError:
            self._send(400, {"error": "invalid Content-Length"})
            return
        if n < 0 or n > MAX_REQUEST_BYTES:
            self._send(413, {"error": "request body is too large"})
            return
        try:
            payload = json.loads(self.rfile.read(n) or b"{}")
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send(400, {"error": "request body must be valid JSON"})
            return

        if not isinstance(payload, dict):
            self._send(400, {"error": "request body must be an object"})
            return

        if self.path.startswith("/api/diagnostics/"):
            self.diagnostic_post(payload)
        elif self.path == "/api/pick":
            try:
                self._send(200, {"paths": pick(payload.get("kind", "audio"))})
            except platform_support.PickerUnavailable as e:
                self._send(200, {"paths": [], "error": str(e),
                                 "typePathInstead": True})
            except Exception as e:
                self._send(200, {"paths": [], "error": str(e)})

        elif self.path == "/api/assets":
            files = payload.get("files") or []
            try:
                self._send(200, {"items": [studio_assets(path) for path in files if isinstance(path, str)]})
            except (ValueError, OSError) as exc:
                support_event("PROJECT.INVALID")
                self._send(400, {"error": str(exc)})

        elif self.path.startswith("/api/studio/"):
            self.studio_post(payload)

        elif self.path == "/api/stats/preset":
            try:
                store = usage_store()
                store.save_preset(payload.get("name"), payload.get("look"))
                self._send(200, store.snapshot())
            except ValueError as exc:
                self._send(400, {"error": str(exc)})
            except (OSError, sqlite3.Error) as exc:
                self._send(500, {"error": f"Could not save preset: {exc}"})

        elif self.path == "/api/start":
            files = payload.get("files") or []
            cover = payload.get("cover")
            if not files:
                self._send(400, {"error": "at least one audio file is required"})
                return
            format_name = payload.get("format", DEFAULTS["format"])
            try:
                video_formats.get_video_format(format_name)
            except ValueError as exc:
                self._send(400, {"error": str(exc)})
                return
            jid = uuid.uuid4().hex[:8]
            job = {"id": jid, "status": "running", "stage": "queued",
                   "progress": 0.0, "current": "", "itemIndex": 0,
                   "items": [{"audio": f} for f in files],
                   "log": [], "results": [], "errors": []}
            with JOBS_LOCK:
                JOBS[jid] = job
            settings = {key: payload.get(key, DEFAULTS.get(key))
                        for key in SETTING_KEYS}
            settings["cover"] = cover
            threading.Thread(target=worker, args=(job, settings),
                             daemon=True).start()
            self._send(200, {"jobId": jid})

        elif self.path == "/api/face/preview":
            try:
                self._send(200, face_preview.frames(
                    payload.get("dials") or {},
                    style=payload.get("style", face_render.SOLID),
                    columns=int(payload.get("columns",
                                            face_matrix.DEFAULT_COLUMNS)),
                    motion=float(payload.get("motion", 1.0))))
            except Exception as exc:                    # noqa: BLE001
                self._send(400, {"error": f"Could not draw that face: {exc}"})

        elif self.path == "/api/face/presets":
            self._send(200, {"presets": face_presets.catalogue()})

        elif self.path == "/api/face/save":
            try:
                face_presets.save(payload.get("name", ""),
                                  payload.get("dials") or {})
            except ValueError as exc:
                self._send(400, {"error": str(exc)})
                return
            except OSError as exc:
                self._send(500, {"error": f"Could not save: {exc}"})
                return
            self._send(200, {"presets": face_presets.catalogue()})

        elif self.path == "/api/face/delete":
            try:
                face_presets.delete(payload.get("name", ""))
            except OSError as exc:
                self._send(500, {"error": f"Could not delete: {exc}"})
                return
            self._send(200, {"presets": face_presets.catalogue()})

        elif self.path == "/api/expand":
            # Typed-path fallback for desktops with no file dialog: resolve a
            # pasted path the same way the picker would have.
            raw = os.path.expanduser(str(payload.get("path", "")).strip())
            kind = payload.get("kind", "audio")
            if not raw or not os.path.exists(raw):
                self._send(200, {"paths": [],
                                 "error": f"No such file or folder: {raw}"})
                return
            if kind == "audioFolder":
                if not os.path.isdir(raw):
                    self._send(200, {"paths": [],
                                     "error": "That path is not a folder."})
                    return
                try:
                    found = scan_audio_folder(raw)
                except (ValueError, OSError) as exc:
                    support_event("PROJECT.INVALID")
                    self._send(200, {"paths": [], "error": str(exc)})
                    return
                self._send(200, {
                    "paths": found,
                    "error": "" if found
                             else "No supported audio files in that folder."})
            elif kind == "folder":
                self._send(200, {"paths": [raw]} if os.path.isdir(raw)
                           else {"paths": [],
                                 "error": "That path is not a folder."})
            else:
                self._send(200, {"paths": [raw]} if os.path.isfile(raw)
                           else {"paths": [],
                                 "error": "That path is not a file."})

        elif self.path == "/api/reveal":
            shown = platform_support.reveal(payload.get("path", ""))
            self._send(200, {"ok": shown})
        else:
            self._send(404, {"error": "not found"})


def open_window(url):
    """Show the UI in a native window if we can, else in the browser.

    The interface is already a local web page and the backend is already
    Python, so a desktop shell only has to supply a window — not a second
    runtime. pywebview uses the operating system's own webview, which is why
    it is a megabyte rather than the couple of hundred an embedded browser
    would cost, and why there is no second toolchain to build with.
    """
    try:
        import webview
    except ImportError:
        webbrowser.open(url)
        return False
    try:
        webview.create_window("Protoke", url,
                              width=1280, height=860, min_size=(940, 640))
        webview.start()
    except Exception:                                  # noqa: BLE001
        # Any desktop that cannot host a webview still has a browser.
        webbrowser.open(url)
        return False
    return True


class LoopbackStudioServer(ThreadingHTTPServer):
    def server_bind(self):
        # The studio serves a numeric loopback address. Reverse DNS can delay
        # startup on a disconnected machine and serves no purpose here.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def serve(window=True):
    with diagnostic_session():
        run_browser_server(window)


def run_browser_server(window):
    srv = LoopbackStudioServer(("127.0.0.1", PORT), Handler)
    url = f"http://127.0.0.1:{PORT}/?token={SERVER_TOKEN}"
    print(f"Protoke running on http://127.0.0.1:{PORT}  (Ctrl+C to quit)")
    if not window:
        threading.Timer(0.8, lambda: webbrowser.open(url)).start()
        try:
            srv.serve_forever()
        except KeyboardInterrupt:
            print("\nBye")
        return

    threading.Thread(target=srv.serve_forever, daemon=True).start()
    if open_window(url):
        # The window owns the session: closing it ends the run.
        print("Bye")
        return
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        print("\nBye")


def serve_native(ready_path):
    """Run the same studio API for the native application's lifetime."""
    with diagnostic_session(), LoopbackStudioServer(("127.0.0.1", 0), Handler) as server:
        lyric_sync.write_json(ready_path, {
            "url": f"http://127.0.0.1:{server.server_port}",
            "token": SERVER_TOKEN,
        })

        def watch_parent():
            sys.stdin.buffer.read(1)
            with JOBS_LOCK:
                for job in JOBS.values():
                    if job.get("status") == "running" and job.get("_cancel") is not None:
                        stop_studio_render(job)
            server.shutdown()

        threading.Thread(target=watch_parent, daemon=True).start()
        server.serve_forever()


# ------------------------------------------------------------------ CLI render (testing / headless)

def resolve_output_path(rendered, requested):
    """Where ``--out`` actually wants the finished file.

    The render decides its own filename, so ask it where the file went rather
    than recomputing the path from ``--out`` — the two only agreed while both
    sat in the same folder. A folder for ``--out`` is an easy mistake and used
    to end in a traceback, so accept one and keep the rendered name.
    """
    if not requested:
        return rendered
    if os.path.isdir(requested):
        return os.path.join(requested, os.path.basename(rendered))
    return requested


def cli_render(args):
    job = {"id": "cli", "status": "running", "stage": "queued",
           "progress": 0.0, "current": "", "itemIndex": 0,
           "items": [{"audio": args.audio}], "log": [],
           "results": [], "errors": []}
    settings = dict(DEFAULTS)
    settings.update({"cover": args.cover, "reuseJson": True,
                     "outputDir": os.path.dirname(os.path.abspath(args.out)),
                     "format": args.format, "lineCount": args.lines,
                     "lyricPosition": args.lyric_position,
                     "visualMode": args.visual, "waveform": args.waveform,
                     "extremeMode": args.extreme, "bpm": args.bpm,
                     "partyEffect": args.party_effect,
                     "engine": args.engine, "face": args.face,
                     "faceColor": args.face_color or "",
                     "facePlacement": args.face_placement,
                     "faceScale": args.face_scale,
                     "faceGlow": not args.no_face_glow,
                     "faceMotion": args.face_motion,
                     "faceStyle": args.face_style,
                     "faceBlink": args.blink_every,
                     "faceColumns": args.face_columns,
                     "faceVocals": not args.no_face_vocals,
                     "separateVocals": args.separate_vocals,
                     "separationQuality": args.separation_quality,
                     "keepVocalStem": args.keep_vocal_stem,
                     "faceExpression": args.face_expression})
    normalise_settings(settings)
    if args.accent:
        settings["accent"] = args.accent
    if args.preset:
        settings["preset"] = args.preset
    if args.json:
        base = os.path.splitext(args.audio)[0] + ".json"
        if os.path.abspath(args.json) != os.path.abspath(base):
            import shutil
            shutil.copy(args.json, base)
    rendered = process_item(job, job["items"][0], settings)
    destination = resolve_output_path(rendered, args.out)
    if os.path.abspath(rendered) != os.path.abspath(destination):
        import shutil
        shutil.move(rendered, destination)
    for l in job["log"]:
        print(l)
    print("Rendered:", destination)


def main(argv=None):
    """Entry point for both the console script and ``python3 app.py``."""
    ap = argparse.ArgumentParser(prog="protoke")
    ap.add_argument("--native-service", metavar="READY_FILE", help=argparse.SUPPRESS)
    ap.add_argument("--prepare-worker", metavar="REQUEST_FILE", help=argparse.SUPPRESS)
    ap.add_argument("--render", action="store_true", help="headless render")
    ap.add_argument("--browser", action="store_true",
                    help="open the interface in a browser rather than in a "
                         "desktop window")
    ap.add_argument("--audio")
    ap.add_argument("--json")
    ap.add_argument("--cover")
    ap.add_argument("--out")
    ap.add_argument("--accent")
    ap.add_argument("--preset")
    ap.add_argument("--format", choices=tuple(video_formats.VIDEO_FORMATS),
                    default=DEFAULTS["format"])
    ap.add_argument("--lines", type=int, choices=range(1, 6),
                    default=DEFAULTS["lineCount"])
    ap.add_argument("--lyric-position", choices=("lower", "center"),
                    default=DEFAULTS["lyricPosition"])
    ap.add_argument("--visual", choices=video_effects.VISUAL_MODES,
                    default=DEFAULTS["visualMode"])
    ap.add_argument("--waveform", choices=video_effects.WAVEFORM_MODES,
                    default=DEFAULTS["waveform"])
    ap.add_argument("--extreme", action="store_true",
                    help="enable rapid flashing and audio-reactive shaders")
    ap.add_argument("--bpm", type=float, default=DEFAULTS["bpm"],
                    help="Party Hard tempo; 0 estimates it from the audio")
    ap.add_argument("--party-effect", choices=tuple(party_motion.EFFECT_LABELS),
                    default=DEFAULTS["partyEffect"], help="use one frame motion or shuffle")
    ap.add_argument("--engine",
                    choices=(transcribe.AUTOMATIC,
                             *(engine.name for engine in transcribe.ENGINES)),
                    default=DEFAULTS["engine"],
                    help="transcription engine; 'auto' picks the best "
                         "installed one")
    ap.add_argument("--engines", action="store_true",
                    help="list transcription engines and whether each can run")
    ap.add_argument("--face", action="store_true",
                    help="overlay the animated face (turns the equaliser off)")
    ap.add_argument("--face-color",
                    help="face colour as #RRGGBB; defaults to the sung-word "
                         "colour")
    ap.add_argument("--face-placement", choices=tuple(face_render.PLACEMENTS),
                    default=DEFAULTS["facePlacement"])
    ap.add_argument("--face-scale", type=float,
                    default=DEFAULTS["faceScale"],
                    help="face width as a fraction of the frame (0.15–1.2)")
    ap.add_argument("--no-face-glow", action="store_true",
                    help="draw the face without its neon bloom")
    ap.add_argument("--no-face-vocals", action="store_true",
                    help="disable audio-driven mouth movement between timed lyrics")
    ap.add_argument("--separate-vocals", action=argparse.BooleanOptionalAction,
                    default=DEFAULTS["separateVocals"],
                    help="isolate the voice when a separator is available")
    ap.add_argument("--separation-quality", choices=separate.QUALITIES,
                    default=separate.FAST,
                    help="'fast' is Demucs and is enough to find the voice; "
                         "'smooth' is MDX-Net and is slower but cleaner")
    ap.add_argument("--keep-vocal-stem", action="store_true",
                    help="also write the isolated vocal beside the track")
    ap.add_argument("--separators", action="store_true",
                    help="list vocal separators and whether each can run")
    ap.add_argument("--blink-every", type=float,
                    default=face_expression.BLINK_EVERY,
                    help="average seconds between blinks; rested eyes go "
                         "about 10, an awake talking person nearer 4 or 5")
    ap.add_argument("--face-style", choices=face_render.STYLES,
                    default=DEFAULTS["faceStyle"],
                    help="'solid' draws smooth outlines; 'matrix' samples "
                         "them onto a lit-cell grid like an LED visor")
    ap.add_argument("--face-columns", type=int,
                    default=face_matrix.DEFAULT_COLUMNS,
                    help="cells across the face in matrix style")
    ap.add_argument("--face-motion", type=float,
                    default=DEFAULTS["faceMotion"],
                    help="how freely the head bobs and tilts; 0 holds it still")
    ap.add_argument("--face-expression",
                    choices=tuple(face_expression.EXPRESSIONS),
                    default=DEFAULTS["faceExpression"],
                    help="the resting face; singing and blinks override it")
    a = ap.parse_args(argv)
    if a.prepare_worker:
        raise SystemExit(run_prepare_worker(a.prepare_worker))
    if a.separators:
        for engine in separate.probe():
            mark = "yes" if engine["available"] else "no "
            note = engine["reason"] or engine["detail"]
            print(f"  [{mark}] {engine['name']:<10} {engine['label']:<30} {note}")
            if not engine["available"] and engine["installHint"]:
                print(f"          install: {engine['installHint']}")
        raise SystemExit(0)
    if a.engines:
        for engine in transcribe.probe():
            mark = "yes" if engine["available"] else "no "
            note = engine["reason"] or engine["detail"]
            print(f"  [{mark}] {engine['name']:<16} {engine['label']:<26} {note}")
            if not engine["available"] and engine["installHint"]:
                print(f"          install: {engine['installHint']}")
        raise SystemExit(0)
    if a.native_service:
        serve_native(a.native_service)
    elif a.render:
        missing = [name for name in ("audio", "out")
                   if not getattr(a, name)]
        if missing:
            ap.error("--render requires " + ", ".join("--" + name for name in missing))
        cli_render(a)
    else:
        serve(window=not a.browser)


if __name__ == "__main__":
    main()
