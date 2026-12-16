"""Bridge from the recognition workflow to the native acoustic performance pass.

`protokealign perform` (Swift, ONNX Runtime) runs the music-lyrics character model on the master,
fuses its words with the speech recogniser's (calibrated onsets, conservative gap filling, passage
arbitration, recognised repetition groups) and writes the acoustic performance timeline v2: continuous
channels, vocal activity and unlabelled vocal events on the master clock.  Python only finds the
model, launches the pass and caches its result; it adds no Python dependency.

The model is MIT licensed (redbaty/ytm-lyrics-aligner, pinned revision and checksums below) and is
downloaded only by the acoustic setup choice in Settings.  Analysis is cached by recording, stem,
recogniser words and lyrics, so changing visual settings never reruns it.
"""
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.request import urlopen

import platform_support

VERSION = 1
REPOSITORY = "redbaty/ytm-lyrics-aligner"
REVISION = "5a75dac46091289a9040ac88fca5cf288ea85699"
FILES = {
    "aligner-int8.onnx": "5bb8ae0e6ce301e366514c2210912d5454fd4e8433c76084d3932a1f1e481c20",
    "vocab.json": "d5cfe4824d661f406b027e7ffcaa0847de938a0590fb78f148862c1d53309b27",
}
SIZE_MB = 588


def managed_root():
    return Path(platform_support.cache_dir()) / "models" / "music-lyrics" / REVISION


@lru_cache(maxsize=8)
def _digest(path, modified, size):
    sha = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            sha.update(block)
    return sha.hexdigest()


def _verified(path, expected):
    try:
        resolved = Path(path).resolve(strict=True)
        info = resolved.stat()
        return resolved.is_file() and _digest(str(resolved), info.st_mtime_ns, info.st_size) == expected
    except OSError:
        return False


def discover():
    """The folder holding the verified pinned files, or None."""
    hub = Path(os.environ.get("HF_HUB_CACHE") or Path(os.environ.get("HF_HOME")
               or Path.home() / ".cache" / "huggingface") / "hub")
    candidates = [managed_root(), hub / ("models--" + REPOSITORY.replace("/", "--")) / "snapshots" / REVISION]
    if os.environ.get("PROTOKE_MUSIC_MODEL_DIR"):
        candidates.insert(0, Path(os.environ["PROTOKE_MUSIC_MODEL_DIR"]).expanduser())
    for folder in candidates:
        if all(_verified(folder / name, sha) for name, sha in FILES.items()):
            return folder
    return None


def command():
    return os.environ.get("PROTOKE_PHONETIC_CLI")


def runtime():
    cli = command()
    if not cli or not os.path.exists(cli):
        return False
    try:
        usage = subprocess.run([cli], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return False
    return "protokealign perform" in (usage.stdout + usage.stderr)


def status():
    return {"installed": discover() is not None, "runtime": runtime(), "revision": REVISION,
            "folder": str(managed_root())}


def install(log=lambda line: None):
    """Only after the explicit setup choice. Files are verified before they are published."""
    root = managed_root()
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".install-", dir=root) as temporary:
        for name, sha in FILES.items():
            if _verified(root / name, sha):
                continue
            log(f"Downloading {name}")
            path = Path(temporary) / name
            url = f"https://huggingface.co/{REPOSITORY}/resolve/{REVISION}/{name}"
            with urlopen(url, timeout=60) as response, path.open("wb") as target:
                shutil.copyfileobj(response, target, 1 << 20)
            if not _verified(path, sha):
                raise ValueError(f"The downloaded music model did not match its pinned checksum ({name}).")
            os.replace(path, root / name)
    return status()


def _identity(path):
    if not path or not os.path.isfile(path):
        return None
    info = os.stat(path)
    return [os.path.abspath(path), info.st_size, info.st_mtime_ns]


def cache_root():
    root = Path(platform_support.cache_dir()) / "recognition"
    root.mkdir(parents=True, exist_ok=True)
    return root


def analyse(audio, stem, words, lyrics, stage=lambda name: None, progress=lambda value: None,
            diagnostic=lambda line: None, memory="auto"):
    """Run (or reuse) the native pass. Returns (timeline dict, timeline path) or (None, None)."""
    folder, cli = discover(), command()
    if not folder or not runtime():
        return None, None
    plain = [{"text": w["text"], "start": float(w["start"]), "end": float(w["end"])} for w in words]
    key = hashlib.sha256(json.dumps([VERSION, REVISION, _identity(audio), _identity(stem), plain, lyrics or "",
                                     _identity(cli)], sort_keys=True).encode()).hexdigest()
    out = cache_root() / "performance" / f"{key}.json"
    if out.is_file():
        try:
            return json.loads(out.read_text(encoding="utf-8")), str(out)
        except (OSError, ValueError):
            out.unlink(missing_ok=True)
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="perform-", dir=out.parent) as temporary:
        transcript = Path(temporary) / "transcript.json"
        transcript.write_text(json.dumps(plain), encoding="utf-8")
        argv = [cli, "perform", "--audio", audio, "--transcript", str(transcript), "--model-dir", str(folder),
                "--cache", str(cache_root() / "music-posteriors"), "--memory", memory,
                "--output", str(Path(temporary) / "timeline.json")]
        if stem:
            argv += ["--stem", stem]
        if lyrics and lyrics.strip():
            text = Path(temporary) / "lyrics.txt"
            text.write_text(lyrics, encoding="utf-8")
            argv += ["--lyrics", str(text)]
        with subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True) as worker:
            for line in worker.stderr:
                line = line.strip()
                if line.startswith("stage:"):
                    stage(line.partition(":")[2])
                elif line.startswith("progress:"):
                    try:
                        progress(float(line.partition(":")[2]))
                    except ValueError:
                        pass
                elif line:
                    diagnostic(line)
            if worker.wait():
                return None, None
        os.replace(Path(temporary) / "timeline.json", out)
    return json.loads(out.read_text(encoding="utf-8")), str(out)


def fused_words(timeline):
    """The fused word stream in the recogniser's word format (provenance kept per word)."""
    return [{"text": w["text"], "start": float(w["start"]), "end": float(w["end"]), "timing": w.get("timing"),
             **({"language": w["language"]} if w.get("language") else {})} for w in (timeline or {}).get("words", [])]


def summary(timeline):
    counts = (timeline or {}).get("counts", {})
    activity = (timeline or {}).get("activity", {})
    events = (timeline or {}).get("events", [])
    return (f"{len((timeline or {}).get('words', []))} words ({counts.get('retimed', 0)} starts refined, "
            f"{counts.get('gapInserts', 0)} recovered, {sum(1 for p in (timeline or {}).get('passages', []) if p.get('decision') == 'replace')} passages re-recognised), "
            f"{len(events)} vocal events, {sum(1 for e in events if e.get('unlabelled'))} without words, "
            f"{activity.get('activeSeconds', 0):.0f} s of vocal activity")
