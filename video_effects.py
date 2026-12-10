"""FFmpeg visual-treatment filters and lightweight tempo estimation."""

from __future__ import annotations

import math
import struct
import subprocess


VISUAL_MODES = ("still", "ambient", "party")
WAVEFORM_MODES = ("off", "center", "bottom", "side")
PARTY_SAMPLE_RATE = 2400
PARTY_FRAME_RATE = 60


def _hex(value, fallback="FFD400"):
    text = str(value or "").strip().lstrip("#")
    if len(text) == 6 and all(ch in "0123456789abcdefABCDEF" for ch in text):
        return text.upper()
    return fallback


def _edge_glow(accent, strength=1.0):
    """Approximate a short edge falloff with concentric translucent strokes."""
    colour = _hex(accent)
    layers = ((0, 10, .11), (10, 10, .085), (20, 10, .063),
              (30, 10, .044), (40, 10, .028), (50, 10, .014))
    return ",".join(
        "drawbox="
        f"x={inset}:y={inset}:w=iw-{inset * 2}:h=ih-{inset * 2}:"
        f"color=0x{colour}@{alpha * strength:.3f}:t={thickness}"
        for inset, thickness, alpha in layers
    )


def build_filter_graph(profile, subtitle_path, settings, face_path=None,
                       party_commands=None, equaliser_path=None, motion_map=None):
    """Return ``(filter_complex, audio_map)`` for one complete render.

    ``subtitle_path`` and ``face_path`` must already be escaped for FFmpeg's
    subtitles filter. ``audio_map`` is either an output label or the original
    input stream.

    The face is burned in before the lyrics and after every visual treatment,
    so it always sits on the artwork and under the words no matter which
    motion mode is running.
    """
    width, height = int(profile["width"]), int(profile["height"])
    mode = settings.get("visualMode", "ambient")
    waveform = settings.get("waveform", "bottom")
    party = mode == "party" and bool(party_commands)
    extreme = party and bool(settings.get("extremeMode"))
    controls = settings.get("motionControls")
    hue_enabled = controls is None or controls["hue"]
    lights_enabled = party and controls is not None and controls["lights"]
    if mode not in VISUAL_MODES:
        mode = "ambient"
    if waveform not in WAVEFORM_MODES:
        waveform = "bottom"

    video = ["fps=60"]
    if mode == "ambient":
        video.extend([
            "zoompan="
            "z='1.035+0.006*sin(on/55)':"
            "x='iw/2-(iw/zoom/2)+sin(on/49)*5':"
            "y='ih/2-(ih/zoom/2)+cos(on/61)*5':"
            f"d=1:s={width}x{height}:fps=60",
            "eq=brightness='0.010*sin(2*PI*t/4.2)':saturation=1.05:eval=frame",
            _edge_glow(settings.get("accent"), .68),
        ])

    graph = [f"[0:v]{','.join(video)}[base]"]
    if party:
        graph = [f"[0:v]fps=60,sendcmd=f={party_commands},split[clean][motion]"]
        if motion_map:
            graph.extend(motion_map.filters(width, height))
        effect = []
        source = "warped" if motion_map else "motion"
        if hue_enabled:
            hue = f"hue@party=h=0:s={1.78 if extreme else 1.34}"
            if controls is None:
                effect.append(hue)
            else:
                graph.append(f"[{source}]split[hue_base][hue_in];[hue_in]{hue}[hue_out]")
                graph.append(f"[hue_out][hue_base]blend=all_mode=normal:"
                             f"all_opacity={controls['hueStrength']:.3f}[colour]")
                source = "colour"
        if extreme:
            effect.extend([
                "rgbashift=rh=9:rv=-4:bh=-9:bv=4:edge=wrap",
                "eq@flash=brightness=-0.035:contrast=1.16:saturation=1.45",
            ])
        if controls is None:
            effect.append(_edge_glow(settings.get("accent"), 1.72 if extreme else 1.28))
        graph.append(f"[{source}]{','.join(effect) or 'null'}[wet]")

    shader = extreme and waveform != "off"
    audio_map = "1:a:0"
    if equaliser_path and shader:
        graph.append("[1:a]asplit=2[audioout][shadersource]")
        audio_map = "[audioout]"
    elif waveform != "off" and not equaliser_path:
        branches = "3[audioout][wavesource][shadersource]" if shader else "2[audioout][wavesource]"
        graph.append(f"[1:a]asplit={branches}")
        audio_map = "[audioout]"

    if shader:
        graph.append(
            "[shadersource]showspectrum=s=320x180:slide=scroll:"
            "mode=combined:color=rainbow:scale=cbrt:fscale=log:"
            "saturation=2:gain=3:fps=30,tmix=frames=8,gblur=sigma=5,"
            f"scale={width}:{height}:flags=fast_bilinear,format=yuv420p[shader]")
        graph.append("[wet][shader]blend=all_mode=screen:all_opacity=0.34[reactive]")
    if party:
        wet = "reactive" if shader else "wet"
        graph.append(f"[{wet}][clean]blend@party=all_mode=normal:all_opacity=0[base]")

    base = "base"
    if lights_enabled:
        graph.append("[base]split[unlit][light_in]")
        graph.append(f"[light_in]{_edge_glow(settings.get('accent'), 1.72 if extreme else 1.28)}[lit]")
        graph.append("[lit][unlit]blend@lights=all_mode=normal:all_opacity=0[light_base]")
        base = "light_base"
    visual_input = base
    if equaliser_path:
        graph.append(f"[{base}]subtitles={equaliser_path}[decorated]")
        visual_input = "decorated"
    elif waveform != "off":
        colour = _hex(settings.get("accent"))
        if waveform == "bottom":
            wave_height = max(72, round(height * .085))
            margin = max(28, round(height * .035))
            graph.append(
                f"[wavesource]showfreqs=s={width}x{wave_height}:mode=bar:"
                f"r=30:colors=0x{colour}@0.62:ascale=sqrt:fscale=log:"
                "averaging=4"
                ",format=rgba,"
                "colorkey=0x000000:0.12:0.08[wave]")
            graph.append(
                f"[{base}][wave]overlay=0:H-h-{margin}:"
                "format=auto[decorated]")
        else:
            wave_width = max(78, round(width * .07))
            margin = max(24, round(width * .025))
            graph.append(
                f"[wavesource]showfreqs=s={height}x{wave_width}:mode=bar:"
                f"r=30:colors=0x{colour}@0.60:ascale=sqrt:fscale=log:"
                "averaging=4"
                ",format=rgba,"
                "colorkey=0x000000:0.12:0.08,transpose=1[wave]")
            graph.append(
                f"[{base}][wave]overlay=W-w-{margin}:0:"
                "format=auto[decorated]")
        visual_input = "decorated"

    if face_path:
        graph.append(f"[{visual_input}]subtitles={face_path}[faced]")
        visual_input = "faced"
    graph.append(f"[{visual_input}]subtitles={subtitle_path}[video]")
    return ";".join(graph), audio_map


def _levels(samples, sample_rate, frames_per_second):
    if not samples or sample_rate <= 0:
        return [], 0.0
    hop = max(1, round(sample_rate / frames_per_second))
    envelope = []
    for start in range(0, len(samples) - hop + 1, hop):
        frame = samples[start:start + hop]
        envelope.append(math.sqrt(sum(value * value for value in frame) / hop))
    return envelope, sample_rate / hop


def _onsets(envelope, frame_rate):
    novelty = []
    history_frames = max(1, round(frame_rate * 0.2))
    for index, value in enumerate(envelope):
        history = envelope[max(0, index - history_frames):index]
        baseline = sum(history) / len(history) if history else value
        novelty.append(max(0.0, value - baseline))
    peak = max(novelty, default=0.0)
    if peak <= 1e-8:
        return []
    return [value / peak for value in novelty]


def _novelty(samples, sample_rate):
    """``(onset novelty, frame_rate)`` — where energy rises in the track."""
    envelope, frame_rate = _levels(samples, sample_rate, 40)
    if len(envelope) < 80:
        return [], 0.0
    return _onsets(envelope, frame_rate), frame_rate


def estimate_bpm_from_samples(samples, sample_rate=400.0, minimum=60, maximum=180):
    """Estimate tempo from mono PCM samples using energy-onset autocorrelation."""
    novelty, frame_rate = _novelty(samples, sample_rate)
    if not novelty:
        return None

    candidates = []
    seen_lags = set()
    for bpm in range(int(minimum), int(maximum) + 1):
        lag = max(1, round(frame_rate * 60.0 / bpm))
        if lag in seen_lags:
            continue
        seen_lags.add(lag)
        score = sum(novelty[i] * novelty[i - lag]
                    for i in range(lag, len(novelty)))
        score /= max(1, len(novelty) - lag)
        candidates.append((score, lag))
    score, lag = max(candidates)
    if score <= 1e-5:
        return None
    return round(frame_rate * 60.0 / lag, 1)


def estimate_tempo_and_phase(samples, sample_rate=400.0, minimum=60,
                             maximum=180):
    """``(bpm, phase_seconds, confidence)`` — the beat, and whether there is one.

    Tempo alone is not enough to move a head to the music: at the right rate
    but the wrong phase it nods precisely between the beats, which looks worse
    than not moving. The phase is the offset whose pulse train collects the
    most onset energy.

    ``confidence`` is how far the winning tempo stands above the rest of the
    field. Narration, free-time music and ambient beds have no beat to find,
    and every candidate scores about the same — a head bobbing to a tempo
    nobody can hear is worse than a still one, so the caller uses this to
    decide whether to bob at all.
    """
    novelty, frame_rate = _novelty(samples, sample_rate)
    if not novelty:
        return None, 0.0, 0.0
    return _tempo_and_phase(novelty, frame_rate, minimum, maximum)


def _tempo_and_phase(novelty, frame_rate, minimum, maximum):
    candidates = []
    seen_lags = set()
    for bpm in range(int(minimum), int(maximum) + 1):
        lag = max(1, round(frame_rate * 60.0 / bpm))
        if lag in seen_lags:
            continue
        seen_lags.add(lag)
        score = sum(novelty[i] * novelty[i - lag]
                    for i in range(lag, len(novelty)))
        score /= max(1, len(novelty) - lag)
        candidates.append((score, lag))
    if not candidates:
        return None, 0.0, 0.0
    score, lag = max(candidates)
    if score <= 1e-5:
        return None, 0.0, 0.0
    average = sum(item[0] for item in candidates) / len(candidates)
    confidence = (score / average - 1.0) if average > 0 else 0.0

    best_offset, best_energy = 0, -1.0
    for offset in range(lag):
        energy = sum(novelty[index]
                     for index in range(offset, len(novelty), lag))
        if energy > best_energy:
            best_energy, best_offset = energy, offset
    return (round(frame_rate * 60.0 / lag, 1), best_offset / frame_rate,
            max(0.0, confidence))


def decode_for_tempo(audio_path, ffmpeg, seconds=90, sample_rate=400):
    """A low-rate PCM decode. Pass no time limit for track-wide analysis."""
    cmd = [ffmpeg, "-v", "error"]
    if seconds is not None:
        cmd += ["-t", str(seconds)]
    cmd += ["-i", audio_path, "-ac", "1", "-ar", str(sample_rate),
            "-f", "f32le", "pipe:1"]
    try:
        result = subprocess.run(cmd, capture_output=True,
                                timeout=seconds + 30 if seconds is not None else 900)
    except (OSError, subprocess.TimeoutExpired):
        return []
    if result.returncode or len(result.stdout) < 4:
        return []
    count = len(result.stdout) // 4
    return [value[0] for value in struct.iter_unpack(
        "<f", result.stdout[:count * 4])]


def estimate_bpm(audio_path, ffmpeg, seconds=90):
    """Approximate BPM for a track, or None."""
    return estimate_bpm_from_samples(
        decode_for_tempo(audio_path, ffmpeg, seconds), 400.0)


def estimate_tempo(audio_path, ffmpeg, seconds=90):
    """``(bpm, phase_seconds, confidence)`` for a track."""
    return estimate_tempo_and_phase(
        decode_for_tempo(audio_path, ffmpeg, seconds), 400.0)


def _party_beats(onsets, rate, manual_bpm):
    """Find a local pulse, then snap accepted beats to audible onsets."""
    beats = []
    block, context = round(rate * 4), round(rate * 2)
    tolerance = round(rate * 0.095)
    for start in range(0, len(onsets), block):
        end = min(start + block, len(onsets))
        origin = max(0, start - context)
        stop = min(end + context, len(onsets))
        local = onsets[origin:stop]
        if manual_bpm:
            tempo = manual_bpm
            period = rate * 60 / tempo
            pulse = [round(index * period)
                     for index in range(math.ceil(len(local) / period))]
            offset = max(range(max(1, round(period))), key=lambda phase:
                         sum(local[phase + step] for step in pulse
                             if phase + step < len(local)))
        else:
            tempo, phase, confidence = _tempo_and_phase(local, rate, 60, 180)
            if not tempo or confidence < 0.25:
                continue
            period = rate * 60 / tempo
            offset = phase * rate

        threshold = max(0.06, 0.32 * max(local))
        matches = []
        expected = 0
        for beat in range(math.ceil(len(local) / period)):
            centre = round(offset + beat * period)
            if centre >= len(local):
                break
            expected += 1
            lower = max(0, centre - tolerance)
            upper = min(len(local), centre + tolerance + 1)
            peak = max(range(lower, upper), key=local.__getitem__)
            if local[peak] < threshold:
                continue
            # Use the leading edge of the transient rather than its loudest frame.
            onset = peak
            while onset > max(lower, peak - 3) and local[onset - 1] >= local[peak] * 0.5:
                onset -= 1
            matches.append(origin + onset)
        if len(matches) < max(2, expected * 0.5):
            continue
        for onset in matches:
            if start <= onset < end and (not beats or onset - beats[-1][0] >= rate * 0.24):
                beats.append((onset, tempo))
    return beats


def party_timeline(samples, sample_rate, manual_bpm=None):
    """Return visual strength and detected beat times for one entire song."""
    levels, rate = _levels(samples, sample_rate, 80)
    if not levels:
        return [], []
    onsets = _onsets(levels, rate)
    beats = _party_beats(onsets, rate, manual_bpm) if onsets else []

    envelope = []
    level = 0.0
    attack = 1 - math.exp(-1 / (rate * 0.18))
    release = 1 - math.exp(-1 / (rate * 0.36))
    for value in levels:
        level += (value - level) * (attack if value > level else release)
        envelope.append(level)
    ordered = sorted(envelope)
    reference = max(0.01, ordered[int(len(ordered) * 0.90)])

    strength, beat_index, rhythm = [], 0, 0.0
    last_beat, last_tempo = -rate * 2, 0.0
    for index, level in enumerate(envelope):
        if beat_index < len(beats) and index == beats[beat_index][0]:
            last_beat, last_tempo = beats[beat_index]
            beat_index += 1
        rhythmic = min(1.0, last_tempo / 135) if index - last_beat < rate * 1.05 else 0.0
        rhythm += (rhythmic - rhythm) * (attack if rhythmic > rhythm else release)
        energy = max(0.0, min(1.0, (level / reference - 0.16) / 0.72))
        energy = energy * energy * (3 - 2 * energy)
        strength.append((index / rate, energy * (0.25 + 0.75 * rhythm)))
    return strength, [index / rate for index, _ in beats]


def party_command_script(strength, beats, extreme=False, beat_offset=0, controls=None):
    """FFmpeg commands for the wet/dry mix and onset-timed colour changes."""
    if not strength:
        return ""
    commands = {}
    previous = None
    last_light = None
    beat_index = -1
    last_index = len(strength) - 1
    sample_rate = 1 / strength[1][0] if last_index else PARTY_FRAME_RATE
    frames = max(1, math.ceil(strength[-1][0] * PARTY_FRAME_RATE))
    for frame in range(0, frames, 2):
        index = min(last_index, round(frame * sample_rate / PARTY_FRAME_RATE))
        opacity = round(strength[index][1], 3)
        if opacity != previous:
            commands[frame] = [f"blend@party all_opacity {opacity:.3f}"]
            previous = opacity
        if controls and controls["lights"]:
            time = frame / PARTY_FRAME_RATE
            while beat_index + 1 < len(beats) and beats[beat_index + 1] <= time:
                beat_index += 1
            if beat_index >= 0:
                gap = beats[beat_index + 1] - beats[beat_index] if beat_index + 1 < len(beats) else .5
                phase = beat_offset + beat_index + (time - beats[beat_index]) / max(.24, gap)
            else:
                phase = time * 2
            pulse = .38 + .62 * (1 + math.cos(math.tau * phase * controls["lightsSpeed"])) / 2
            light = round(opacity * pulse * controls["lightsStrength"], 3)
            if light != last_light:
                commands.setdefault(frame, []).append(f"blend@lights all_opacity {light:.3f}")
                last_light = light

    hue_enabled = controls is None or controls["hue"]
    step = (83 if extreme else 57) * (controls["hueSpeed"] if controls else 1)
    if beat_offset and hue_enabled:
        commands.setdefault(0, []).append(f"hue@party h {beat_offset * step % 360:.3f}")
    for number, time in enumerate(beats, start=beat_offset + 1):
        frame = math.ceil(time * PARTY_FRAME_RATE)
        angle = number * step % 360
        if hue_enabled:
            commands.setdefault(frame, []).append(f"hue@party h {angle:.3f}")
        index = min(last_index, round(time * sample_rate))
        if extreme and strength[index][1] > 0.3:
            commands.setdefault(frame, []).append("eq@flash brightness 0.20")
            commands.setdefault(frame + 3, []).append("eq@flash brightness -0.035")

    return "".join(
        f"{max(0.0, frame / PARTY_FRAME_RATE - 0.000001):.6f} "
        + ", ".join(commands[frame]) + ";\n"
        for frame in sorted(commands)
    )
