"""The app's own model store, `protoke models`, seen from the service.

The tool downloads, checks and removes the pinned models without any Python
package. A download that stops for any reason continues where it was. Where
the tool is missing (Linux and Windows clients, a plain checkout) the callers
keep their Python downloads.
"""

import json
import os
import subprocess
import tempfile

import platform_support


#: A status reads sizes only; it takes a few hundredths of a second.
STATUS_SECONDS = 20


class StoreFailure(RuntimeError):
    """The store said no, in words for the person."""


def tool():
    path = os.environ.get("PROTOKE_DIRECTOR_CLI")
    return path if path and os.path.isfile(path) and os.access(path, os.X_OK) else None


def available():
    return tool() is not None


def root():
    return os.path.join(platform_support.cache_dir(), "models")


def _environment():
    """The tool looks in the same shared cache as this service, whatever home folder it was started with."""
    return {**os.environ, "HF_HUB_CACHE": platform_support.hub_cache()}


def _rows(answer, code):
    try:
        document = json.loads(answer)
    except ValueError:
        document = {}
    rows = document.get("models") if isinstance(document, dict) else None
    if code or not isinstance(rows, list):
        reason = document.get("error") if isinstance(document, dict) else None
        raise StoreFailure(reason or f"The model store stopped (code {code}).")
    return rows


def _ask(action, names, seconds=None):
    try:
        done = subprocess.run([tool(), "models", action, "--root", root(), *names], stdin=subprocess.DEVNULL,
                              env=_environment(), capture_output=True, text=True, errors="replace", timeout=seconds)
    except subprocess.TimeoutExpired as exc:
        raise StoreFailure("The model store does not answer.") from exc
    except OSError as exc:
        raise StoreFailure(str(exc)) from exc
    return {row["id"]: row for row in _rows(done.stdout, done.returncode)}


def status(*names):
    """{id: row} with `state` (ready, damaged, absent), `folder`, `bytes`, `removable` and `partial`."""
    return _ask("status", names, STATUS_SECONDS)


def verify(*names):
    """`status` after reading every file again."""
    return _ask("verify", names)


def remove(*names):
    """`status` after deleting Protoke's own copies. Shared copies stay."""
    return _ask("remove", names)


def install(name, progress=lambda fraction, message: None):
    """The folder of the complete model. Only after an explicit choice in Settings: it downloads. `progress` may raise to stop; what arrived is kept."""
    from transcribe import native

    with tempfile.TemporaryFile() as answer:
        try:
            worker = subprocess.Popen([tool(), "models", "install", "--root", root(), "--attached", name], env=_environment(),
                                      stdin=subprocess.PIPE, stdout=answer, stderr=subprocess.PIPE, text=True, errors="replace")
        except OSError as exc:
            raise StoreFailure(str(exc)) from exc
        try:
            native.follow(worker, progress)
        finally:
            if worker.poll() is None:
                worker.kill()
            worker.wait()
            worker.stdin.close()
        answer.seek(0)
        return _rows(answer.read(), worker.returncode)[0]["folder"]
