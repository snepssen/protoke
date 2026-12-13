"""One-time, in-app setup of the speech-recognition and acoustic-recognition components.

Each component is prepared by a single choice in Settings and then kept: the
runtime packages stay in Protoke's `.venv`, model files stay in the shared
Hugging Face cache or Protoke's model cache, and eSpeak NG stays where the
package manager put it. Setup is idempotent: every step first checks whether
its result is already present and skips it, so pressing the button again only
repairs what is missing. Nothing is downloaded without that explicit choice.
"""

import os
import platform
import subprocess
import sys
import threading
import time

import bootstrap
import ipa_model
from transcribe import hub, mlx_parakeet, onnx_parakeet
from workshop import programs

ESPEAK = programs.Program(
    "espeak-ng", ("espeak-ng",), "turns written lyrics into expected phonemes", False,
    {"brew": "espeak-ng", "apt": "espeak-ng", "dnf": "espeak-ng", "pacman": "espeak-ng"},
    version_args=("--version",))

SPEECH, ACOUSTIC = "speech", "acoustic"
_LOCK = threading.Lock()
_JOBS = {}


def apple_silicon():
    return sys.platform == "darwin" and platform.machine() == "arm64"


def speech_model():
    """The repository and file patterns the automatic engine will load."""
    if apple_silicon():
        return mlx_parakeet.DEFAULT_MODEL, None
    repo = onnx_parakeet._repo(onnx_parakeet.DEFAULT_MODEL)
    return repo, ["config.json", "vocab.txt", "encoder-model.onnx*", "decoder_joint-model.onnx*"]


def _python_has(module):
    python = bootstrap.venv_python()
    return os.path.exists(python) and subprocess.run(
        [python, "-c", f"import {module}"], capture_output=True, **programs.no_console()).returncode == 0


def _snapshot_ready(repo):
    folder = hub.snapshot_dir(repo)
    return os.path.isfile(os.path.join(folder, "config.json"))


def speech_status():
    repo, _ = speech_model()
    module = "parakeet_mlx" if apple_silicon() else "onnx_asr"
    runtime = _python_has(module)
    model = _snapshot_ready(repo)
    return {"ready": runtime and model, "runtime": runtime, "model": model,
            "engine": "Parakeet (MLX)" if apple_silicon() else "Parakeet (ONNX)",
            "modelRepository": repo, "modelFolder": hub.snapshot_dir(repo),
            "restartNeeded": runtime and os.path.realpath(sys.executable)
            != os.path.realpath(bootstrap.venv_python())}


def acoustic_status():
    model = ipa_model.status()
    espeak = programs.locate("espeak-ng")
    manager = programs.current_manager()
    espeak_line = programs.install_line(ESPEAK, manager)
    return {"ready": bool(model["installed"] and model["runtime"] and espeak),
            "model": model["installed"], "analyser": model["runtime"],
            "analyserBundled": bool(os.environ.get("PROTOKE_PHONETIC_CLI")),
            "espeak": espeak, "espeakInstallable": bool(
                manager and ESPEAK.package_for(manager) and not programs.MANAGERS[manager]["needs_root"]),
            "espeakCommand": espeak_line, "revision": model["revision"],
            "modelFolder": str(ipa_model.managed_root())}


STATUS = {SPEECH: speech_status, ACOUSTIC: acoustic_status}


def _download_speech(log):
    repo, patterns = speech_model()
    code = ("import sys; from transcribe import hub; "
            "print(hub.pinned_snapshot(sys.argv[1], None if len(sys.argv) < 3 else sys.argv[2:]))")
    argv = [bootstrap.venv_python(), "-c", code, repo, *(patterns or [])]
    log(f"Downloading the pinned {repo} model")
    done = subprocess.run(argv, cwd=bootstrap.HERE, capture_output=True, text=True,
                          **programs.no_console())
    if done.returncode:
        detail = (done.stderr or done.stdout).strip().splitlines()
        raise RuntimeError(detail[-1] if detail else "The speech model download failed.")


def setup_speech(log):
    state = speech_status()
    if not state["runtime"]:
        for argv in bootstrap.engine_steps():
            failure = bootstrap.run(argv, log)
            if failure:
                raise RuntimeError(failure)
    else:
        log("Speech recognition runtime already installed")
    if not _snapshot_ready(state["modelRepository"]):
        _download_speech(log)
    else:
        log("Speech model already downloaded")


def setup_acoustic(log):
    if not programs.locate("espeak-ng"):
        manager = programs.current_manager()
        argv = programs.command_for(ESPEAK, manager) if manager else None
        if not argv or programs.MANAGERS[manager]["needs_root"]:
            line = programs.install_line(ESPEAK, manager) or "your system's package manager"
            raise RuntimeError(f"eSpeak NG needs administrator rights here. Install it with: {line}")
        failure = bootstrap.run(argv, log)
        if failure:
            raise RuntimeError(failure)
    else:
        log("eSpeak NG already installed")
    if ipa_model.discover() is None:
        log("Downloading and verifying the 318 MB phoneme model")
        ipa_model.install()
    else:
        log("Phoneme model already downloaded")
    if not ipa_model.status()["runtime"]:
        raise RuntimeError("This Protoke build has no native acoustic analyser. "
                           "Word timing from speech recognition remains available.")


SETUP = {SPEECH: setup_speech, ACOUSTIC: setup_acoustic}


def status(name):
    with _LOCK:
        job = dict(_JOBS.get(name, {}))
    return {**STATUS[name](), "running": job.get("running", False),
            "log": job.get("log", [])[-12:], "error": job.get("error")}


def start(name):
    """Begin setting up `name` in the background; a second press while it runs is ignored."""
    if name not in SETUP:
        raise ValueError(f"Unknown component {name!r}")
    with _LOCK:
        if _JOBS.get(name, {}).get("running"):
            return status(name)
        job = _JOBS[name] = {"running": True, "log": [], "error": None, "started": time.time()}

    def log(line):
        with _LOCK:
            job["log"].append(str(line))

    def work():
        try:
            SETUP[name](log)
            log("Ready")
        except Exception as exc:  # noqa: BLE001 - shown to the person in Settings
            with _LOCK:
                job["error"] = str(exc)
        finally:
            with _LOCK:
                job["running"] = False

    threading.Thread(target=work, name=f"setup-{name}", daemon=True).start()
    return status(name)
