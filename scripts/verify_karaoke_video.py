#!/usr/bin/env python3
"""Measure lit glyph frames and audio clicks in deterministic syllable exports."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import wave

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_check
import karaoke_timing
import render_composition
import lyrics_engine
import platform_support
import video_formats


def command(*args):
    return subprocess.check_output(args)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--native-cli", type=Path)
    parser.add_argument("--short", action="store_true", help="Run the fixture matrix at 60 fps only.")
    args = parser.parse_args()
    args.output.mkdir()
    ffmpeg = platform_support.find_ffmpeg()
    if not ffmpeg:
        raise RuntimeError("The fixture requires FFmpeg with libass.")
    cover = args.output / "black.png"
    ci_check.png(cover, rgb=(0, 0, 0))
    rate = 48000
    clocks = [(0.605, 0.953, 1.316), (1.785, 2.118, 2.477)]
    words = [dict(text="KALE", start=a, end=c) for a,b,c in clocks]
    clicks = [a for a,b,c in clocks] + [b for a,b,c in clocks]
    pcm = np.zeros(3*rate,dtype="<i2")
    for at in clicks:
        start = round(at*rate)
        pcm[start:start+400] = np.rint(20000*np.sin(np.arange(400)*2*np.pi*1000/rate)).astype("<i2")
    audio = args.output / "clicks.wav"
    with wave.open(str(audio),"wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(pcm.tobytes())
    timeline = args.output / "fixture.words.json"
    timeline.write_text(json.dumps({"lines":[{"words":words}]}))
    scores = {}
    offsets = {}
    for mode in ("syllable", "progressive"):
        overlay = {"mode":mode,"words":[{"index":i,"text":"KALE","baselineReliable":True,"baselineManual":False,
                   "baselineMicroseconds":[round(a*1e6),round(c*1e6)],"syllables":[
                       {"text":"KA","graphemes":["K","A"],"start":a,"end":b},
                       {"text":"LE","graphemes":["L","E"],"start":b,"end":c}]} for i,(a,b,c) in enumerate(clocks)]}
        projected = karaoke_timing.project_timeline(words,[words],overlay,3)
        assert all(w.get("karaokeUnits") for w in projected[0])
        for geometry in ("landscape","portrait"):
            profile = video_formats.get_video_format(geometry)
            ass = args.output / f"{geometry}-{mode}.ass"
            lyrics_engine.transcript_to_ass(timeline,ass,{"accent":"#00FF00","active":"#FFFFFF","inactive":"#AAAAAA"},
                                           font="Helvetica",video_format=geometry,timeline=projected)
            for fps in ((60,) if args.short else (24, 30, 60)):
                ident = f"{geometry}-{mode}-{fps}fps"
                movie = args.output / (ident+".mp4")
                if args.native_cli:
                    scene = args.output / (ident + ".json")
                    scene.write_text(json.dumps(render_composition.recipe(profile, 3, cover, ass, fps=fps)))
                    staged = args.output / "video-only.mp4"
                    subprocess.run([args.native_cli, scene, "--output", staged], check=True,
                                   stdout=subprocess.DEVNULL)
                    subprocess.run([ffmpeg, "-v", "error", "-i", staged, "-i", audio, "-map", "0:v",
                                    "-map", "1:a", "-c:v", "copy", "-c:a", "aac", "-t", "3", movie], check=True)
                    staged.unlink()
                else:
                    subprocess.run([ffmpeg,"-nostdin","-v","error","-f","lavfi","-i",
                                    f"color=c=black:s={profile['width']}x{profile['height']}:r={fps}:d=3","-i",audio,
                                    "-vf",f"subtitles={ass.name}","-c:v","libx264","-preset","ultrafast","-pix_fmt","yuv420p",
                                    "-c:a","aac","-t","3",movie],cwd=args.output,check=True)
                measurements = command(ffmpeg,"-v","error","-i",movie,"-vn","-ac","1","-ar",str(rate),"-f","f32le","-")
                samples = np.frombuffer(measurements,dtype="<f4")
                events = []
                for t in sorted(clicks):
                    i = round(t*rate)
                    peak = np.flatnonzero(abs(samples[i-480:i+480])>0.20)
                    events.append((i-480+int(peak[0]))/rate)
                # Downsample to count distinct accent shapes without reading full-size RGB frames.
                raw = command(ffmpeg,"-v","error","-i",movie,"-an","-vf","scale=256:256","-pix_fmt","rgb24","-f","rawvideo","-")
                frames = np.frombuffer(raw,dtype=np.uint8).reshape(-1,256,256,3)
                green = (frames[...,1]>125) & (frames[...,0]<100) & (frames[...,2]<100)
                ids = [frame.tobytes() for frame in green]
                starts = [i for i in range(len(ids)) if green[i].any() and (i == 0 or ids[i]!=ids[i-1])]
                found = []
                for target, event in zip(sorted(clicks), events):
                    # The expected shape changes only at event boundaries. A progressive
                    # intermediate grapheme has its own later boundary.
                    valid = [i for i in starts if -1/fps <= i/fps-target <= 2/fps]
                    if not valid:
                        raise AssertionError(f"{ident}: no lit glyph transition near {target:.3f}s")
                    i = min(valid, key=lambda n: abs(n / fps - target))
                    if abs(i / fps - event) > 1 / fps + 0.002:
                        raise AssertionError(f"{ident}: lyric is more than one frame from its audio cue")

                    found.append({"sourceSeconds":target,"audioEventSeconds":event,"frame":i,"visualSeconds":i/fps,
                                  "visualMinusAudioMs":round((i/fps-event)*1000,3)})
                scores[ident] = found
                lit = np.any(green, axis=(1, 2))
                ends = np.flatnonzero(lit[:-1] & ~lit[1:]) + 1
                offsets[ident] = []
                for _, _, target in clocks:
                    end = min(ends, key=lambda n: abs(n / fps - target), default=None)
                    if end is None or abs(end / fps - target) > 1 / fps + 0.002:
                        raise AssertionError(f"{ident}: no lyric offset within one frame of {target:.3f}s")
                    offsets[ident].append({"sourceSeconds": target, "frame": int(end), "visualSeconds": end/fps,
                                           "errorMs": round((end/fps-target)*1000, 3)})
    (args.output/"visual-timing.json").write_text(json.dumps(scores,indent=2))
    (args.output/"visual-offsets.json").write_text(json.dumps(offsets,indent=2))
    print(args.output/"visual-timing.json")


if __name__ == "__main__":
    main()
