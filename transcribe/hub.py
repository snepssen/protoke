"""Recognition models pinned to a commit, and where a copy of them is.

onnx-asr and parakeet-mlx both fetch the newest commit of a model repository,
so a change upstream would reach the app unnoticed. Every model either engine
offers by default is pinned here; moving a pin is a deliberate edit.
"""

from __future__ import annotations

import importlib.util
import os

import model_store
import platform_support
from .base import NOT_INSTALLED, EngineFailed

REVISIONS = {
    "istupakov/parakeet-tdt-0.6b-v2-onnx": "0bbb45a3365852604aef28b538a8f066f4ccaa85",
    "istupakov/parakeet-tdt-0.6b-v3-onnx": "8f23f0c03c8761650bdb5b40aaf3e40d2c15f1ce",
    "mlx-community/parakeet-tdt-0.6b-v2": "8ae155301e23d820d82aa60d24817c900e69e487",
}

#: Where a repository whose history was rewritten still has the same files.
SOURCES = {"istupakov/parakeet-tdt-0.6b-v2-onnx": "f30bb8fa4f0001aad62d645f4d5400ed44fbc376"}

#: What `protoke models` calls the two it installs, and their exact sizes.
STORED = {
    "istupakov/parakeet-tdt-0.6b-v2-onnx": ("parakeet-onnx", {
        "config.json": 97, "vocab.txt": 9384, "decoder_joint-model.onnx": 35792059,
        "encoder-model.onnx": 41770866, "encoder-model.onnx.data": 2435420160}),
    "mlx-community/parakeet-tdt-0.6b-v2": ("parakeet-mlx", {"config.json": 36176, "model.safetensors": 2471559904}),
}


def folders(repo):
    """Where `repo` may be: Protoke's own copy, then the shared cache."""
    own = [os.path.join(model_store.root(), STORED[repo][0], REVISIONS[repo])] if repo in STORED else []
    moved = [os.path.join(os.path.dirname(snapshot_dir(repo)), SOURCES[repo])] if repo in SOURCES else []
    return [*own, snapshot_dir(repo), *moved]


def installed(repo, complete):
    """The folder with the model, or None. The store, where there is one, also
    passes over a copy it found damaged; `complete` only looks at the files."""
    if repo in STORED and model_store.available():
        name = STORED[repo][0]
        try:
            row = model_store.status(name)[name]
            return row["folder"] if row["state"] == "ready" else None
        except (model_store.StoreFailure, KeyError):
            pass
    return next((folder for folder in folders(repo) if complete(folder)), None)


def can_fetch(repo):
    """Whether preparing a song may download `repo`. In the app, models are
    downloaded from Settings only: gigabytes are never a side effect."""
    return not (repo in STORED and model_store.available()) and importlib.util.find_spec("huggingface_hub") is not None


def holds(folder, names, repo=None):
    """Whether every file is there, at its pinned size when `repo` has one."""
    sizes = STORED[repo][1] if repo in STORED else {}
    try:
        return all(os.path.isfile(path := os.path.join(folder, name)) and
                   os.path.getsize(path) == sizes.get(name, os.path.getsize(path)) for name in names)
    except OSError:
        return False


def snapshot_dir(repo):
    """Where the pinned (or, unpinned, any) snapshot of `repo` would be cached."""
    snapshots = os.path.join(platform_support.hub_cache(), "models--" + repo.replace("/", "--"), "snapshots")
    revision = REVISIONS.get(repo)
    return os.path.join(snapshots, revision) if revision else snapshots


def fetch(repo, allow_patterns=None, stored=True):
    """A folder with the pinned model, downloaded where `can_fetch` allows it.
    What cannot be had is an engine's failure: another recogniser may be
    installed already. `stored` is False for files the store does not hold."""
    if stored and repo in STORED and model_store.available():
        folder = installed(repo, lambda folder: False)
        if folder is None:
            raise EngineFailed(NOT_INSTALLED)
        return folder
    try:
        return pinned_snapshot(repo, allow_patterns)
    except Exception as exc:
        reason = (str(exc).splitlines() or [type(exc).__name__])[0]
        raise EngineFailed(f"The speech model could not be downloaded: {reason}") from exc


def pinned_snapshot(repo, allow_patterns=None):
    """A local directory holding `repo` at its pinned commit, downloading it
    the first time. None for a repository that isn't pinned, so the engine
    falls back to its own download."""
    revision = REVISIONS.get(repo)
    if revision is None:
        return None
    from huggingface_hub import snapshot_download

    source = SOURCES.get(repo, revision)
    for wanted in dict.fromkeys((revision, source)):
        try:
            # A cached launch never contacts the Hub.
            return snapshot_download(repo, revision=wanted, allow_patterns=allow_patterns,
                                     local_files_only=True)
        except Exception:
            pass
    return snapshot_download(repo, revision=source, allow_patterns=allow_patterns)
