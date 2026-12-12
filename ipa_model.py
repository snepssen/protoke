"""Local discovery and explicit installation of Protoke's pinned IPA model."""
from functools import lru_cache
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.request import urlopen

import platform_support


REVISION = "0c57084ff1713c6ab2edd62ff710176c705f2a27"
REPOSITORY = "onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX"
FILES = {
    "onnx/model_quantized.onnx": "3d1479b5c70836645a4310902479f7f7e8bbc8c16c58745d918804f4f6f9d120",
    "vocab.json": "d732ab2456c0c017930001dc9af0b41b3b93d25b2eb9740bf9d925508d7d87d0",
}


def managed_root():
    return Path(platform_support.cache_dir()) / "models" / "ipa" / REVISION


@lru_cache(maxsize=24)
def digest(path, modified, size):
    with open(path, "rb") as handle:
        sha = hashlib.sha256()
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            sha.update(block)
        return sha.hexdigest()


def verified(path, expected):
    try:
        resolved = path.resolve(strict=True)
        info = resolved.stat()
        return resolved.is_file() and digest(resolved, info.st_mtime_ns, info.st_size) == expected
    except OSError:
        return False


def discover():
    hub = Path(os.environ.get("HF_HUB_CACHE") or Path(os.environ.get("HF_HOME")
               or Path.home() / ".cache" / "huggingface") / "hub")
    root = os.environ.get("PROTOKE_IPA_MODEL_DIR")
    candidates = [managed_root(), hub / ("models--" + REPOSITORY.replace("/", "--")) / "snapshots" / REVISION]
    if root:
        candidates.insert(0, Path(root).expanduser())
    for candidate in candidates:
        paths = tuple(candidate / relative for relative in FILES)
        if all(path.is_file() for path in paths) and all(verified(path, sha) for path, sha in zip(paths, FILES.values())):
            return paths
    return None


def status():
    command = os.environ.get("PROTOKE_PHONETIC_CLI")
    runtime = False
    if command and shutil.which("espeak-ng"):
        try:
            runtime = subprocess.check_output([command, "ipa-runtime"], text=True, timeout=5).strip() == "available"
        except (OSError, subprocess.SubprocessError):
            pass
    return {"installed": discover() is not None, "revision": REVISION,
            "runtime": runtime}


def install():
    """Only invoked after the explicit download choice. Publish verified files atomically."""
    root = managed_root()
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".install-", dir=root) as temporary:
        for name, sha in FILES.items():
            path = Path(temporary) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            url = f"https://huggingface.co/{REPOSITORY}/resolve/{REVISION}/{name}"
            with urlopen(url, timeout=30) as response, path.open("wb") as target:
                shutil.copyfileobj(response, target, 1024 * 1024)
            if not verified(path, sha):
                raise ValueError(f"The downloaded speech model did not match its pinned checksum ({path.name}).")
        for name in FILES:
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            os.replace(Path(temporary) / name, target)
    return status()
