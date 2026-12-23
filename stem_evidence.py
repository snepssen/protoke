"""Local musical evidence on the master's microsecond clock."""
from __future__ import annotations

import hashlib
import importlib.metadata
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import zipfile

import audio_decode

VERSION = 3
RATE = 24_000
QUALITIES = {"standard": 480, "detailed": 240}
MODES = ("automatic", "master", "supplied", "two-stem", "multi-stem")
ROLES = {
    "vocals": ("vocal", "vocals", "lead vocal", "lead vocals"),
    "backing-vocals": ("backing vocal", "backing vocals", "backing", "choir"),
    "drums": ("drums", "drum", "drum kit", "kick drums"),
    "percussion": ("percussion",),
    "bass": ("bass",),
    "guitar": ("guitar", "guitars", "electric guitar", "acoustic guitar"),
    "piano": ("piano",),
    "keyboards": ("keys", "keyboard", "keyboards"),
    "synth": ("synth", "synths", "synthesizer", "synthesizers", "synthesisers"),
    "strings": ("strings",), "brass": ("brass",),
    "instrument": ("instrument", "instruments", "other", "melodic", "melodic other", "woodwinds"),
    "accompaniment": ("accompaniment", "instrumental", "no vocals"),
    "effects": ("fx", "sfx", "effects", "sound effects"),
}
BANDS = {"sub": (25, 65), "bass": (65, 160), "lowMid": (160, 400),
         "mid": (400, 1800), "highMid": (1800, 3600),
         "treble": (3600, 7500), "presence": (7500, 11_500)}
AUDIO = {".wav", ".flac", ".mp3", ".m4a", ".aac", ".aiff", ".opus", ".ogg"}


def identity(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def key(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, allow_nan=False).encode()).hexdigest()


def label(name):
    return " ".join(re.sub(r"[^\w]+|_", " ", name.casefold()).split())


def probe(path, ffprobe):
    exact = audio_decode.info(path)
    if exact:
        return {"durationUs": round(exact["frames"] / exact["sampleRate"] * 1e6), "sampleRate": exact["sampleRate"],
                "channels": exact["channels"], "encodedOriginUs": 0}
    result = subprocess.run([ffprobe, "-v", "error", "-select_streams", "a:0", "-show_entries",
                             "stream=sample_rate,channels,start_time,duration:format=duration",
                             "-of", "json", str(path)], capture_output=True, check=True, timeout=30)
    info = json.loads(result.stdout)
    stream = info["streams"][0]
    duration = stream.get("duration")
    if duration in (None, "N/A"):
        duration = info["format"]["duration"]
    duration, rate, channels = float(duration), int(stream["sample_rate"]), int(stream["channels"])
    origin = float(stream.get("start_time") or 0)
    if not (math.isfinite(duration) and duration > 0 and math.isfinite(origin)
            and 8_000 <= rate <= 384_000 and 1 <= channels <= 8):
        raise ValueError(f"{Path(path).name} has unsupported audio metadata.")
    return {"durationUs": round(duration * 1e6), "sampleRate": rate, "channels": channels,
            "encodedOriginUs": round(origin * 1e6)}


def manifest_rows(master, digest):
    sidecar = master.with_suffix(".stems.json")
    if not sidecar.exists():
        return None
    data = json.loads(sidecar.read_text(encoding="utf-8"))
    if (not isinstance(data, dict) or data.get("version") != 1 or data.get("masterSHA256") != digest
            or not isinstance(data.get("stems"), list) or len(data["stems"]) > 32):
        raise ValueError(f"{sidecar.name} needs version 1 and the SHA-256 of this master.")
    rows = []
    ids = {"master"}
    for row in data["stems"]:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str) or not isinstance(row.get("path"), str):
            raise ValueError(f"{sidecar.name} has an entry without a valid id or path.")
        stem_id = row["id"]
        path = (sidecar.parent / row["path"]).resolve()
        offset = row.get("offsetUs", 0)
        if (not re.fullmatch(r"[a-zA-Z0-9_-]{1,48}", stem_id) or stem_id in ids or path == master
                or not path.is_relative_to(sidecar.parent) or path.suffix.casefold() not in AUDIO
                or not isinstance(offset, int) or isinstance(offset, bool) or abs(offset) > 600_000_000):
            raise ValueError(f"Invalid stem entry {stem_id} in {sidecar.name}.")
        checksum = row.get("sha256")
        if checksum is not None and (not isinstance(checksum, str) or not path.is_file() or identity(path) != checksum):
            raise ValueError(f"The SHA-256 for {stem_id} differs from {sidecar.name}.")
        role = row.get("role", "instrument")
        if not isinstance(role, str) or not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", role) or role == "master":
            raise ValueError(f"Invalid role for {stem_id} in {sidecar.name}.")
        ids.add(stem_id)
        origin = row.get("origin")
        if origin not in ("classified", "stem-forge", "discovered", "supplied", "separated"):
            origin = "classified"
        rows.append((stem_id, role, path, offset, origin, True))
    return rows


def stem_forge_rows(master, digest, warnings):
    """Recognise the exported inventory. No Stem Forge project state is loaded."""
    matches = []
    for report in sorted(master.parent.glob("*.stemforge.json"))[:32]:
        try:
            if report.stat().st_size > 16 * 1024 * 1024 or not report.resolve().is_relative_to(master.parent):
                continue
            data = json.loads(report.read_bytes())
            if not isinstance(data, dict) or data.get("format") != "stem-forge-export" or data.get("formatVersion") != 1:
                continue
            inventory = data.get("outputs")
            if not isinstance(inventory, list) or not all(isinstance(item, dict) for item in inventory):
                continue
            if any(row.get("kind") == "master" and row.get("file") == master.name and row.get("sha256") == digest
                   for row in inventory):
                matches.append((report, inventory))
        except (OSError, ValueError):
            continue
    if not matches:
        return None
    if len(matches) > 1:
        warnings.append(f"Choose one Stem Forge collection in {master.stem}.stems.json. Several export inventories match.")
        return []
    report, inventory = matches[0]
    rows = []
    identifiers = set()
    for entry in inventory[:32]:
        raw = entry.get("group")
        if entry.get("kind") != "stem" or not isinstance(raw, str):
            continue
        stem_id = raw.replace("_", "-")
        if stem_id in identifiers or not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", stem_id) or stem_id == "master":
            warnings.append(f"Conflicting stem group {raw} in {report.name}.")
            continue
        try:
            path = (report.parent / entry["file"]).resolve()
            if (not path.is_relative_to(master.parent) or path.suffix.casefold() not in AUDIO
                    or path == master or identity(path) != entry.get("sha256")):
                raise ValueError("stem path or SHA-256 differs")
        except (TypeError, KeyError, OSError, ValueError) as exc:
            warnings.append(f"Verify the {stem_id} audio listed by {report.name}. {exc}")
            continue
        identifiers.add(stem_id)
        role = "instrument" if stem_id == "melodic" else stem_id
        rows.append((stem_id, role, path, 0, "stem-forge", False))
    return rows


def discovered_rows(master, digest, warnings):
    name = label(master.stem)
    found = {}
    folders = [master.with_name(master.stem + " Stems"), master.with_name(master.stem + " (Stems)")]
    shared = master.parent / "stems"
    # Generic sibling directories need a matching master reference.
    references = (master.parent, shared)
    for folder in references:
        if not folder.is_dir():
            continue
        if any(identity(ref) == digest for ref in folder.iterdir()
               if ref.is_file() and label(ref.stem) in {"master", "reference"} and ref.suffix.casefold() in AUDIO):
            folders.append(shared)
            break
    candidates = [(path, label(path.stem)[len(name) + 1:]) for path in master.parent.iterdir()
                  if label(path.stem).startswith(name + " ")]
    for folder in folders:
        if folder.is_dir():
            candidates.extend((path, label(path.stem).removeprefix(name + " ")) for path in folder.iterdir())
    for path, part in candidates:
        if path.resolve() == master or not path.is_file() or path.suffix.casefold() not in AUDIO:
            continue
        if not path.resolve().is_relative_to(master.parent):
            continue
        part = re.sub(r"^\d+\s+", "", part)
        for role, aliases in ROLES.items():
            if part in aliases:
                found.setdefault(role, set()).add(path.resolve())
    rows = []
    for role, paths in sorted(found.items()):
        if len(paths) == 1:
            rows.append((role, role, paths.pop(), 0, "discovered", False))
        else:
            warnings.append(f"Choose a {role} source in {master.stem}.stems.json. Candidates: "
                            + ", ".join(sorted(path.name for path in paths)))
    return rows


def project_rows(declared):
    rows = []
    ids = {"master"}
    for row in declared:
        ident = row.get("id")
        path = Path(row["path"])
        role = row.get("role")
        offset = row.get("offsetUs", 0)
        origin = row.get("origin", "classified")
        if (not isinstance(ident, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,48}", ident)
                or ident in ids or not isinstance(role, str) or role == "master"
                or not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", role) or type(offset) is not int
                or abs(offset) > 600_000_000 or origin not in ("classified", "stem-forge", "discovered", "supplied", "separated")
                or path.suffix.casefold() not in AUDIO or identity(path) != row.get("sha256")):
            raise ValueError("A declared project stem has invalid timing or content.")
        ids.add(ident)
        rows.append((ident, role, path, offset, origin, True))
    return rows


def sources(audio, mode, ffprobe, *, vocal=None, separated=None, declared_sources=None):
    master = Path(audio).resolve()
    digest = identity(master)
    reference = probe(master, ffprobe)
    warnings = []
    tracks = [{"id": "master", "role": "master", "path": str(master), "sha256": digest,
               "origin": "master", "offsetUs": 0, **reference}]
    rows = []
    if mode != "master":
        declared = project_rows(declared_sources) if declared_sources is not None else manifest_rows(master, digest)
        if declared is None:
            declared = stem_forge_rows(master, digest, warnings)
        rows = declared if declared is not None else discovered_rows(master, digest, warnings)
        if vocal:
            rows = [row for row in rows if row[1] != "vocals" and row[0] != "vocals"]
            warnings = [message for message in warnings if not message.startswith("Choose a vocals ")]
            rows.append(("vocals", "vocals", Path(vocal), 0, "supplied", False))
    for role, path in (separated or {}).items():
        if not any(row[1] == role for row in rows):
            rows.append((role, role, Path(path), 0, "separated", False))
    for stem_id, role, path, offset, origin, explicit in rows:
        try:
            if stem_id in {track["id"] for track in tracks}:
                raise ValueError("stem identifier has already been used.")
            meta = probe(path, ffprobe)
            length = meta["durationUs"]
            overlap = min(reference["durationUs"], offset + length) - max(0, offset)
            tolerance = max(120_000, min(2_000_000, reference["durationUs"] // 100))
            if overlap <= 0 or (not explicit and abs(length - reference["durationUs"]) > tolerance):
                raise ValueError("duration differs from the master. Declare its intentional offset or padding in the stem manifest.")
            if not explicit and abs(meta["encodedOriginUs"] - reference["encodedOriginUs"]) > 120_000:
                raise ValueError("encoded time origin differs from the master. Declare its alignment in the stem manifest.")
            stem_hash = identity(path)
            if stem_hash == digest:
                raise ValueError("audio is identical to the master.")
            tracks.append({"id": stem_id, "role": role, "path": str(path), "sha256": stem_hash,
                           "origin": origin, "offsetUs": offset, **meta})
        except (ValueError, KeyError, TypeError, IndexError, OSError, subprocess.SubprocessError) as exc:
            warnings.append(f"{path.name}: {exc}")
    return tracks, warnings


def separate_collection(audio, mode, cache, progress=None):
    from separate import create, available, install_summary, SeparationUnavailable
    from platform_support import cache_dir
    choices = available()
    if not choices:
        raise SeparationUnavailable(install_summary())
    provider = choices[0].name
    engine = create(provider, model_dir=os.path.join(cache_dir(), "models"))
    roles = {"vocals": "vocals", "accompaniment": "no_vocals"} if mode == "two-stem" else {
        "vocals": "vocals", "drums": "drums", "bass": "bass", "instrument": "other"}
    version = importlib.metadata.version("audio-separator" if provider == "uvr" else "demucs")
    model = "UVR-MDX-NET-Inst_HQ_3" if mode == "two-stem" and provider == "uvr" else "htdemucs"
    target = Path(cache) / "separated" / key([identity(audio), mode, provider, version, model])
    target.mkdir(parents=True, exist_ok=True)
    paths = {role: str(target / (name + ".wav")) for role, name in roles.items()}
    if all(Path(path).is_file() and Path(path).stat().st_size > 44 for path in paths.values()):
        return paths, True
    engine.separate_collection(audio, paths, progress)
    return paths, False


def decoded(source, cache, ffmpeg):
    directory = Path(cache) / "decoded"
    directory.mkdir(parents=True, exist_ok=True)
    destination = directory / (key([source["sha256"], RATE, "mono-f32-v1", ffmpeg]) + ".f32")
    if destination.exists():
        size = destination.stat().st_size
        nominal = source["durationUs"] * RATE * 4 / 1e6
        if size >= 4 and size % 4 == 0 and abs(nominal - size) <= RATE * 4 * 1.5:
            return destination, True
    with tempfile.NamedTemporaryFile(dir=directory, delete=False) as handle:
        temporary = handle.name
    try:
        # Both decoders give the same samples, so they share cached results.
        Path(temporary).write_bytes(audio_decode.decode(source["path"], ffmpeg, RATE))
        os.replace(temporary, destination)
    finally:
        Path(temporary).unlink(missing_ok=True)
    return destination, False


def smooth(samples, step, attack=.07, release=.30):
    import numpy as np
    result = np.empty(len(samples), dtype=np.float32)
    value = 0.0
    up, down = (1 - math.exp(-step / max(.001, s)) for s in (attack, release))
    for i, sample in enumerate(samples.tolist()):
        value += (sample - value) * (up if sample > value else down)
        result[i] = value
    return result


def features(pcm, hop, role):
    import numpy as np
    window = 1024
    fft_size = 2048
    count = 1 + len(pcm) // hop

    def windows(size, start, stop, down=1):
        left = start * hop - size // 2
        right = (stop - 1) * hop + size // 2
        samples = pcm[max(0, left):min(len(pcm), right)]
        if left < 0 or right > len(pcm):
            samples = np.pad(samples, (max(0, -left), max(0, right - len(pcm))))
        return np.lib.stride_tricks.sliding_window_view(samples, size)[::hop, ::down]
    frequency = np.fft.rfftfreq(fft_size, 1 / RATE)
    hann = np.hanning(window).astype(np.float32)
    names = ("peak", "rms", "centroid", "bandwidth", "rolloff", "flatness", "flux", "pitchHz",
             "pitchConfidence", "harmonic", "bassFlux", "trebleFlux")
    result = {name: np.zeros(count, dtype=np.float32) for name in (*names, *BANDS)}
    previous = np.zeros((1, len(frequency)), dtype=np.float32)
    for start in range(0, count, 512):
        sl = slice(start, start + 512)
        frame = windows(window, start, min(count, sl.stop))
        result["peak"][sl] = np.abs(frame).max(axis=1)
        result["rms"][sl] = np.sqrt(np.mean(frame ** 2, axis=1))
        spectrum = np.abs(np.fft.rfft(frame * hann, n=fft_size)).astype(np.float32) / hann.sum()
        power = spectrum ** 2
        total = power.sum(axis=1)
        safe = np.maximum(total, 1e-12)
        centroid = power @ frequency / safe
        result["centroid"][sl] = centroid
        result["bandwidth"][sl] = np.sqrt((power * (frequency - centroid[:, None]) ** 2).sum(axis=1) / safe)
        result["rolloff"][sl] = frequency[(np.cumsum(power, axis=1) < total[:, None] * .85).sum(axis=1)]
        result["flatness"][sl] = np.exp(np.log(power + 1e-12).mean(axis=1)) / (power.mean(axis=1) + 1e-12)
        delta = np.maximum(0, np.diff(np.concatenate((previous, spectrum)), axis=0))
        result["flux"][sl] = np.sqrt((delta ** 2).sum(axis=1))
        previous = spectrum[-1:]
        for name, (low, high) in BANDS.items():
            band = (frequency >= low) & (frequency < high)
            result[name][sl] = np.sqrt(power[:, band].sum(axis=1))
        result["bassFlux"][sl] = np.sqrt((delta[:, (frequency >= 25) & (frequency < 160)] ** 2).sum(axis=1))
        result["trebleFlux"][sl] = np.sqrt((delta[:, frequency >= 3600] ** 2).sum(axis=1))
    # Normalised autocorrelation of a decimated, 72 ms window. Leave mixed/polyphonic
    # roles unavailable. Periodicity is a confidence proxy, not a note transcription.
    if role in {"vocals", "bass"}:
        pitch_window = 1728
        down = 4
        low_lag, high_lag = (7, 86) if role == "vocals" else (20, 171)
        for start in range(0, count, 512):
            sl = slice(start, start + 512)
            block = windows(pitch_window, start, min(count, sl.stop), down)
            x = block - block.mean(axis=1, keepdims=True)
            transform = np.fft.rfft(x, n=1024)
            autoc = np.fft.irfft(abs(transform) ** 2)
            lag = np.arange(low_lag, high_lag + 1)
            summed = np.pad(np.cumsum(x ** 2, axis=1), ((0, 0), (1, 0)))
            norm = np.sqrt(summed[:, x.shape[1] - lag] * (summed[:, -1:] - summed[:, lag]))
            corr = autoc[:, lag] / np.maximum(norm, 1e-8)
            peaks = (corr[:, 1:-1] >= corr[:, :-2]) & (corr[:, 1:-1] > corr[:, 2:])
            scores = np.where(peaks, corr[:, 1:-1], 0)
            good = (scores >= np.maximum(.60, scores.max(axis=1, keepdims=True) * .92))
            index = good.argmax(axis=1) + 1
            confidence = corr[np.arange(len(x)), index]
            voiced = good.any(axis=1) & (result["rms"][sl] >= .008)
            center = corr[np.arange(len(x)), index]
            left = corr[np.arange(len(x)), index - 1]
            right = corr[np.arange(len(x)), index + 1]
            refine = np.clip(.5 * (left - right) / np.minimum(-1e-7, left - 2 * center + right), -.5, .5)
            result["pitchHz"][sl] = np.where(voiced, RATE / down / (lag[index] + refine), 0)
            result["pitchConfidence"][sl] = np.where(voiced, np.clip(confidence, 0, 1), 0)
    step = hop / RATE
    rms = result["rms"]
    result["energy"] = smooth(rms, step)
    result["loudnessDBFS"] = np.maximum(-90, 20 * np.log10(np.maximum(smooth(rms, step, .15, .38), .00003)))
    result["activity"] = smooth(np.clip((rms - .005) / .025, 0, 1), step, .04, .18)
    result["intensity"] = np.clip(result["energy"] / max(.035, float(np.quantile(result["energy"], .95))), 0, 1)
    result["harmonic"] = result["pitchConfidence"] * (1 - result["flatness"])
    result["pitchMovement"] = np.where(np.r_[False, result["pitchHz"][:-1] > 0] & (result["pitchHz"] > 0),
                                       np.abs(np.diff(result["pitchHz"], prepend=0)), 0)
    result["localTempo"] = np.zeros(len(rms), dtype=np.float32)
    result["rhythmConfidence"] = np.zeros(len(rms), dtype=np.float32)
    result["dynamics"] = np.abs(np.diff(result["energy"], prepend=0)).astype(np.float32)
    result["frication"] = result["activity"] * result["flatness"] * (1 - result["pitchConfidence"])
    return result


def events(data, source, step, duration):
    import numpy as np
    rows = []

    def add(kind, i, strength, confidence, method, end=None):
        timestamp = int(i * step + source["offsetUs"])
        until = None if end is None else min(duration, int(end * step + source["offsetUs"]))
        if 0 <= timestamp < duration and (until is None or until > timestamp):
            rows.append({"kind": kind, "time": timestamp, "duration": (until - timestamp) if until else 0,
                         "stem": source["id"], "strength": round(float(np.clip(strength, 0, 1)), 4),
                         "confidence": round(float(confidence), 3), "method": method})

    for kind, field, floor in (("transient", "flux", .008), ("bass-impact", "bassFlux", .006),
                               ("high-impact", "trebleFlux", .006)):
        values = data[field]
        threshold = max(floor, float(np.quantile(values, .88)) * 1.65)
        peaks = np.flatnonzero((values >= threshold) & (values >= np.r_[0, values[:-1]])
                               & (values > np.r_[values[1:], 0]))
        refractory = 85_000 / step
        selected = []
        for i in peaks:
            if selected and i - selected[-1] < refractory:
                if values[i] > values[selected[-1]]:
                    selected[-1] = i
            else:
                selected.append(i)
        for i in selected:
            add(kind, i, values[i] / max(.045, threshold * 2.2), .82, "spectral-flux")
        if kind == "transient":
            counts = np.zeros(len(values), dtype=np.float32)
            counts[selected] = 1
            data["density"] = smooth(counts, step / 1e6, .35, .55) * (1e6 / step) * .35
            if source["role"] in {"master", "drums", "percussion"}:
                for a, b, c in zip(selected, selected[1:], selected[2:]):
                    before, after = (b-a)*step, (c-b)*step
                    if 310_000 <= before <= 1_000_000 and abs(before-after) <= before * .12:
                        add("beat-candidate", b, .65, .56, "similar-neighbour-intervals")
                        data["localTempo"][a:c] = 120_000_000 / (before + after)
                        data["rhythmConfidence"][a:c] = .56
    active = data["activity"] > .3
    starts = np.flatnonzero(active & ~np.r_[False, active[:-1]])
    stops = np.flatnonzero(active & ~np.r_[active[1:], False]) + 1
    vocalist = source["role"] in {"vocals", "backing-vocals"}
    for a, b in zip(starts, stops):
        if (b-a)*step >= 90_000:
            add("vocal-entrance" if vocalist else "entrance", a, data["activity"][a:b].max(), .73, "gated-rms")
            add("vocal-release" if vocalist else "release", b, .6, .65, "gated-rms")
        if (b-a)*step >= 650_000:
            add("sustained", a, data["intensity"][a:b].mean(), .66, "gated-rms", b)
    cursor = 0
    for a, b in [*zip(starts, stops), (len(active), len(active))]:
        if (a-cursor)*step >= 300_000:
            add("silence", cursor, 1, .84, "gated-rms", a)
        cursor = b
    return sorted(rows, key=lambda row: (row["time"], row["kind"]))


def _write(path, write):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temporary = Path(handle.name)
        try:
            write(handle)
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
    try:
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def analyse(tracks, cache, ffmpeg, quality, progress=None):
    import numpy as np
    duration = tracks[0]["durationUs"]
    hop = max(QUALITIES[quality], 24 * math.ceil(duration / 150_000_000))
    step = round(hop * 1e6 / RATE)
    executable = Path(ffmpeg).stat()
    decoder = [ffmpeg, executable.st_size, executable.st_mtime_ns]
    evidence = {"version": VERSION, "stepUs": step, "durationUs": duration, "sources": {},
                "stats": [], "cache": str(cache)}
    for index, source in enumerate(tracks):
        if progress:
            progress(index / len(tracks), f"Measuring {source['role']}…")
        start = time.perf_counter()
        signature = key([VERSION, RATE, hop, np.__version__, source["sha256"], source["role"], decoder])
        feature_path = Path(cache) / "features" / (signature + ".npz")
        event_key = key([signature, source["id"], source["offsetUs"], duration])
        event_path = Path(cache) / "events" / (event_key + ".json")
        try:
            with feature_path.open("rb") as stream, np.load(stream, allow_pickle=False) as cached:
                data = dict(cached)
                if data["rms"].size == 0 or any(not np.isfinite(v).all() for v in data.values()):
                    raise ValueError("Invalid feature cache")
            measured = True
        except (OSError, ValueError, KeyError, EOFError, zipfile.BadZipFile):
            pcm_path, _ = decoded(source, cache, ffmpeg)
            decode_time = time.perf_counter() - start
            data = features(np.memmap(pcm_path, dtype="<f4", mode="r"), hop, source["role"])
            measured = False
        feature_time = time.perf_counter() - start
        try:
            discrete = json.loads(event_path.read_text(encoding="utf-8"))
            if (not measured or not isinstance(discrete, list) or "density" not in data
                    or any(not isinstance(row, dict) or not isinstance(row.get("time"), int)
                           or not isinstance(row.get("kind"), str) or not isinstance(row.get("strength"), (float, int))
                           for row in discrete)):
                raise ValueError("Invalid event cache")
        except (OSError, ValueError):
            discrete = events(data, source, step, duration)
            _write(event_path, lambda handle: handle.write(json.dumps(discrete, separators=(",", ":")).encode()))
        if not measured:
            _write(feature_path, lambda handle: np.savez_compressed(handle, **data))
        evidence["sources"][source["id"]] = {**source, "features": data, "events": discrete,
                                           "signature": event_key}
        evidence["stats"].append({"stem": source["id"], "cached": measured,
                                  "decodeSeconds": 0 if measured else decode_time,
                                  "featureSeconds": feature_time if measured else feature_time - decode_time,
                                  "eventAndStoreSeconds": time.perf_counter() - start - feature_time})
    return evidence


def cache_usage(cache):
    return {folder.name: sum(path.stat().st_size for path in folder.rglob("*") if path.is_file())
            for folder in Path(cache).iterdir() if folder.is_dir()} if Path(cache).is_dir() else {}


def clear_cache(cache):
    for name in ("decoded", "features", "events", "curves"):
        folder = Path(cache) / name
        if folder.is_dir():
            shutil.rmtree(folder)
