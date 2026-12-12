#!/usr/bin/env python3
"""Run the sixth-pass compositor or the native compositor on the same local inputs."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import wave
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import app
import ci_check
import karaoke_timing
import lyrics_engine
import render_composition
import lyric_sync
import video_formats


def measured(metrics, name, operation, *args, **kwargs):
    started = time.perf_counter()
    result = operation(*args, **kwargs)
    metrics[name] = time.perf_counter() - started
    return result


def job_for(audio):
    return dict(status="running", progress=0, items=[{"audio": str(audio)}], log=[])


def sources(folder, audio_source, scene):
    if not audio_source:
        audio = ci_check.fixtures(folder)
        if scene == "advanced":
            dense_lyrics(audio)
        return audio
    audio = folder / audio_source.name
    for path in audio_source.parent.glob(audio_source.stem + ".*"):
        if path.is_file() and path.suffix.lower() in (".wav", ".mp3", ".flac", ".m4a",
                                                        ".png", ".jpg", ".jpeg", ".md", ".json"):
            shutil.copyfile(path, folder / path.name)
    return audio


def dense_lyrics(audio):
    lines = (
        "Silver sparks drift through the midnight air",
        "Quiet circles carry music down the stairs",
        "Café déjà vu glow in violet rain",
        "Bright ribbons cross each other then return",
        "We follow small stars home before sunrise",
    )
    with wave.open(str(audio), "rb") as source:
        audio_format = source.getparams()
        repeated = source.readframes(source.getnframes()) * 5
    with wave.open(str(audio), "wb") as target:
        target.setparams(audio_format)
        target.writeframes(repeated)
    (audio.parent / "fixture.md").write_text("Fixture\n" + "\n".join(lines) + "\n", encoding="utf-8")
    words = []
    for index, word in enumerate(word for line in lines for word in line.split()):
        start = round(0.16 + index * 0.19, 3)
        words.append({"text": word, "start": start, "end": round(start + 0.16, 3)})
    audio.with_suffix(".words.json").write_text(json.dumps(words, ensure_ascii=False), encoding="utf-8")


def assemble(folder, args, metrics):
    audio = sources(folder, args.audio, args.scene)
    job = job_for(audio)
    fmt = "portrait" if args.portrait else "landscape"
    settings = app.normalise_settings({**app.DEFAULTS, "format": fmt, "font": "Helvetica",
                                       "waveform": "off", "visualMode": "still", "accent": "#00FF00",
                                       "preset": args.preset, "reuseJson": True, "separateVocals": False,
                                       "outputDir": str(folder), "face": args.scene in ("visor", "stress")})
    settings.update(automationPreset=args.automation, stemMode=args.stem_mode)
    workspace = folder / "preparation"
    workspace.mkdir()
    prepared = measured(metrics, "projectPreparationSeconds", app.prepare_item, job, {"audio": str(audio)},
                        settings, str(workspace))
    if prepared.get("evidence"):
        metrics["coldMeasuredStages"] = prepared["evidence"]["stats"]
        _, _ = measured(metrics, "cachedEvidenceSeconds", app.prepare_evidence, job, str(audio), settings)
        metrics["musicalCacheBytes"] = app.stem_evidence.cache_usage(app.evidence_cache())
    if prepared["draft"] is not None:
        _, resolved = prepared["draft"].resolved()
        lyric_sync.write_json(prepared["transcript"], {"lines": [{"words": line} for line in resolved]})
    words, lines = lyrics_engine.load_transcript(prepared["transcript"])
    timeline = app.project_presentation(prepared, words, lines)
    if not args.audio and args.scene != "basic":
        overlay = {"mode": "progressive", "words": [
            {"index": i, "text": w["text"], "baselineReliable": True, "baselineManual": False,
             "baselineMicroseconds": [round(w["start"] * 1e6), round(w["end"] * 1e6)],
             "syllables": [
                 {"text": w["text"][:1], "graphemes": [w["text"][:1]], "start": w["start"],
                  "end": (w["start"] + w["end"]) * .5},
                 {"text": w["text"][1:], "graphemes": list(w["text"][1:]), "start": (w["start"] + w["end"]) * .5,
                  "end": w["end"]},
             ]}
            for i, w in enumerate(timeline[0]) if len(w["text"]) > 1 and w.get("timing_reliable", True)
        ]}
        timeline = karaoke_timing.project_timeline(*timeline, overlay, prepared["duration"])
    metrics["preparedWordCount"] = len(timeline[0])
    metrics["preparedSyllableOrGraphemeCues"] = sum(len(word.get("karaokeUnits", [])) for word in timeline[0])
    ass = folder / "lyrics.ass"
    measured(metrics, "lyricLayoutSeconds", app.style_lyrics, prepared["transcript"], ass, settings, 17, timeline)
    face = None
    if settings["face"]:
        face = folder / "visor.ass"
        tempo, phase, confidence = measured(metrics, "tempoSeconds", app.face_tempo, job, str(audio), settings)
        vocals = measured(metrics, "vocalAnalysisSeconds", app.face_vocals, job, str(audio),
                          prepared["companions"], settings)
        measured(metrics, "visorTimelineSeconds", app.build_face_track, job, str(audio),
                 prepared["transcript"], face, settings, fmt, tempo=tempo, beat_phase=phase,
                 beat_confidence=confidence, vocals=vocals)
    profile = dict(video_formats.get_video_format(fmt))
    if args.height and args.height != 1080:
        large = round(args.height * 16 / 9 / 2) * 2
        profile.update(width=args.height if args.portrait else large, height=large if args.portrait else args.height)
    cover = measured(metrics, "coverPreparationSeconds", app.prepare_cover, prepared["cover"], str(folder), fmt, profile)
    return audio, job, settings, profile, Path(cover), ass, face, prepared["duration"], prepared.get("evidence"), timeline[0]


def compatibility(job, audio, settings, profile, cover, ass, face, output, duration, mode, args, metrics):
    def encoder(job, command, duration):
        command[1:1] = ["-benchmark"]
        command[command.index("-framerate") + 1] = str(args.fps)
        graph = command.index("-filter_complex") + 1
        command[graph] = command[graph].replace("fps=60", f"fps={args.fps}")
        command[command.index("-r") + 1] = str(args.fps)
        if mode == "filter":
            end = command.index("-map", command.index("-map") + 1)
            command = command[:end] + ["-an", "-t", f"{duration:.6f}", "-f", "null", "-"]
        elif mode == "videotoolbox":
            start = command.index("-c:v")
            end = command.index("-pix_fmt")
            command[start:end] = ["-c:v", "h264_videotoolbox", "-allow_sw", "0", "-b:v", args.bitrate]
        if "-loglevel" in command:
            command[command.index("-loglevel") + 1] = "info"
        if sys.platform == "darwin":
            command = ["/usr/bin/time", "-l", *command]
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode:
            raise RuntimeError(result.stderr[-4000:])
        if m := re.search(r"utime=([\d.]+)s stime=([\d.]+)s rtime=([\d.]+)s", result.stderr):
            metrics["ffmpegCPUSeconds"] = float(m[1]) + float(m[2])
        if m := re.search(r"(\d+)\s+maximum resident set size", result.stderr):
            metrics["peakResidentBytes"] = int(m[1])
    with patch.object(app, "run_encoder", encoder):
        app.encode_video(job, str(audio), str(cover), str(ass), str(output), duration, settings["preset"],
                         profile, settings, str(face) if face else None, None)


def native(audio, profile, cover, ass, face, output, duration, mode, args, metrics, settings, evidence, words):
    if not args.native_cli:
        raise ValueError("--native-cli is required for GPU benchmarks")
    folder = output.parent
    scene = folder / "composition.json"
    document = measured(metrics, "modulationRecipeSeconds", render_composition.recipe, profile, duration,
                        cover, ass, face, audio=audio, fps=args.fps, stress=args.scene == "stress",
                        settings=settings, evidence=evidence, words=words)
    scene.write_text(json.dumps(document))
    stats = folder / (mode + "-details.json")
    command = [str(args.native_cli.resolve()), str(scene), "--metrics", str(stats)]
    if mode == "gpu-software":
        command += ["--output", "-"]
    elif mode != "gpu":
        video = folder / "video-only.mp4"
        command += ["--output", str(video), "--bitrate", args.bitrate.replace("M", "000000")]
        if mode == "hevc":
            command += ["--codec", "hevc"]
    if sys.platform == "darwin":
        command = ["/usr/bin/time", "-l", *command]
    if mode == "gpu-software":
        software_encoder = [
            app.FFMPEG, "-y", "-v", "error", "-f", "rawvideo", "-pixel_format", "bgra",
            "-video_size", f"{profile['width']}x{profile['height']}", "-framerate", str(args.fps),
            "-i", "-", "-i", audio, "-map", "0:v", "-map", "1:a", "-vf",
            "scale=out_color_matrix=bt709,format=yuv420p", "-r", str(args.fps),
            "-c:v", "libx264", "-preset", args.preset, "-crf", "18",
            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
            "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart", output,
        ]
        if sys.platform == "darwin":
            software_encoder[:0] = ["/usr/bin/time", "-l"]
        with tempfile.TemporaryFile() as log:
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=log) as compositor:
                try:
                    encoder = subprocess.run(software_encoder, stdin=compositor.stdout,
                                             capture_output=True, text=True)
                finally:
                    compositor.stdout.close()
                code = compositor.wait()
                log.seek(0)
                diagnostics = log.read().decode(errors="replace")
            if encoder.returncode or code:
                raise RuntimeError((diagnostics + encoder.stderr)[-4000:])
        if m := re.search(r"(\d+)\s+maximum resident set size", encoder.stderr):
            metrics["ffmpegPeakResidentBytes"] = int(m[1])
        if m := re.search(r"([\d.]+) user\s+([\d.]+) sys", encoder.stderr):
            metrics["ffmpegCPUSeconds"] = float(m[1]) + float(m[2])
    else:
        res = subprocess.run(command, capture_output=True, text=True)
        if res.returncode:
            raise RuntimeError(res.stderr[-4000:])
        diagnostics = res.stderr
    if m := re.search(r"(\d+)\s+maximum resident set size", diagnostics):
        metrics["peakResidentBytes"] = int(m[1])
    if m := re.search(r"([\d.]+) user\s+([\d.]+) sys", diagnostics):
        metrics["nativeCPUSeconds"] = float(m[1]) + float(m[2])
    metrics["native"] = json.loads(stats.read_bytes())
    if mode == "gpu-software":
        frames = metrics["native"]["compositor"]["frameCount"]
        metrics["rawFrameTransferBytes"] = frames * profile["width"] * profile["height"] * 4
    if mode in ("native", "hevc"):
        measured(metrics, "muxSeconds", subprocess.run, [
            app.FFMPEG, "-y", "-v", "error", "-i", video, "-i", audio, "-map", "0:v", "-map", "1:a",
            "-c:v", "copy", "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart", output], check=True)
        metrics["videoStagingBytes"] = video.stat().st_size
        metrics["compressedOverlapBytes"] = metrics["videoStagingBytes"] + output.stat().st_size
        video.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--audio", type=Path, help="Local song with companion artwork and timed lyrics")
    parser.add_argument("--scene", choices=["basic", "advanced", "visor", "stress"], default="basic")
    parser.add_argument("--fps", type=int, choices=[24, 30, 60], default=60)
    parser.add_argument("--height", type=int, choices=[1080, 1440, 2160], default=1080)
    parser.add_argument("--portrait", action="store_true")
    parser.add_argument("--preset", default="medium")
    parser.add_argument("--bitrate", default="12M")
    parser.add_argument("--native-cli", type=Path)
    parser.add_argument("--automation", choices=app.visual_automation.PRESETS, default="off")
    parser.add_argument("--stem-mode", choices=app.stem_evidence.MODES, default="automatic")
    parser.add_argument("--seconds", type=float, help="Render a timed excerpt after preparing the song")
    parser.add_argument("--modes", nargs="+", choices=["software", "filter", "videotoolbox", "gpu", "gpu-software", "native", "hevc"], default=["software", "filter", "videotoolbox"])
    args = parser.parse_args()
    args.out = args.out.resolve()
    args.out.mkdir(parents=True)
    metrics = {}
    audio, job, settings, profile, cover, ass, face, duration, evidence, words = assemble(args.out, args, metrics)
    if args.seconds:
        excerpt = args.out / "excerpt.wav"
        app.cut_media(str(audio), str(excerpt), 0, args.seconds)
        duration = min(duration, args.seconds)
        audio = excerpt
    result = {"scene": args.scene, "automation": args.automation, "stemMode": args.stem_mode,
              "fps": args.fps, "seconds": duration, "width":profile["width"],
              "height":profile["height"], "preparation": metrics, "runs":[]}
    for mode in args.modes:
        timing = {"mode": mode}
        output = args.out / (mode + ".mp4")
        print(f"{mode}: {duration:.3f}s at {args.fps}fps", flush=True)
        if mode in ("gpu", "gpu-software", "native", "hevc"):
            measured(timing, "wallSeconds", native, audio, profile, cover, ass, face, output,
                     duration, mode, args, timing, settings, evidence, words)
        else:
            if args.scene == "stress":
                raise ValueError("Synthetic GPU stress layers do not have a compatibility equivalent")
            measured(timing, "wallSeconds", compatibility, job, audio, settings, profile, cover,
                     ass, face, output, duration, mode, args, timing)
        timing["framesPerSecond"] = duration * args.fps / timing["wallSeconds"]
        timing["realTimeFactor"] = timing["wallSeconds"] / duration
        timing["speedVsRealTime"] = duration / timing["wallSeconds"]
        if output.exists():
            timing["outputBytes"] = output.stat().st_size
        result["runs"].append(timing)
        (args.out / "metrics.json").write_text(json.dumps(result, indent=2) + "\n")
        print(json.dumps(timing), flush=True)


if __name__ == "__main__":
    main()
