"""One-time, in-app setup of the speech-recognition and acoustic-recognition components.

Each component is prepared by a single choice in Settings and then kept: the
runtime packages stay in Protoke's `.venv`, model files stay in Protoke's
model cache or the shared Hugging Face cache, and eSpeak NG stays where the
package manager put it. The app's model store downloads the recognition
models; only without it does Python. Setup is idempotent: every step first checks whether
its result is already present and skips it, so pressing the button again only
repairs what is missing. Nothing is downloaded without that explicit choice.
"""

import importlib
import os
import platform
import subprocess
import sys
import threading
import time

import acoustic_performance
import bootstrap
import ipa_model
import model_store
import platform_support
from separate import uvr
from transcribe import hub, mlx_parakeet, native, onnx_parakeet
from workshop import programs

ESPEAK = programs.Program(
    "espeak-ng", ("espeak-ng",), "turns written lyrics into expected phonemes", False,
    {"brew": "espeak-ng", "apt": "espeak-ng", "dnf": "espeak-ng", "pacman": "espeak-ng"},
    version_args=("--version",))

SPEECH, BACKUP, ACOUSTIC, SEPARATION = "speech", "speechBackup", "acoustic", "separation"
#: What the model store holds for each component. The backup is the portable
#: recogniser, which is the first one everywhere but on Apple silicon.
STORED = {SPEECH: ("parakeet-mlx",), BACKUP: ("parakeet-onnx",), ACOUSTIC: ("ipa", "music-lyrics"), SEPARATION: ()}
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


def offered():
    """The components that mean something on this computer."""
    backup = apple_silicon() and native.runtime_version() and model_store.available()
    return [name for name in SETUP if name != BACKUP or backup]


def _models(name):
    return STORED[BACKUP if name == SPEECH and not apple_silicon() else name]


def _python_has(module):
    python = bootstrap.venv_python()
    return os.path.exists(python) and subprocess.run(
        [python, "-c", f"import {module}"], capture_output=True, **programs.no_console()).returncode == 0


def _stored(names):
    """The model store's rows, or none when it is missing or fails."""
    try:
        return model_store.status(*names) if names and model_store.available() else {}
    except model_store.StoreFailure:
        return {}


def _has(name, otherwise):
    """Whether a model is whole. The store also knows about files of the right size that are damaged."""
    row = _stored((name,)).get(name)
    return row["state"] == "ready" if row else otherwise()


def _speech_folder(repo):
    engine = mlx_parakeet if repo == mlx_parakeet.DEFAULT_MODEL else onnx_parakeet
    return hub.installed(repo, engine._complete)


def _snapshot_ready(repo):
    return _speech_folder(repo) is not None


def speech_status():
    repo, _ = speech_model()
    # The app's own recogniser needs no Python package.
    bundled = bool(native.mlx_version() if apple_silicon() else native.runtime_version())
    runtime = bundled or _python_has("parakeet_mlx" if apple_silicon() else "onnx_asr")
    model = _snapshot_ready(repo)
    return {"ready": runtime and model, "runtime": runtime, "model": model,
            "engine": "Parakeet (MLX)" if apple_silicon() else "Parakeet (ONNX)",
            "modelRepository": repo, "modelFolder": _speech_folder(repo) or hub.folders(repo)[0],
            "restartNeeded": runtime and not bundled and os.path.realpath(sys.executable)
            != os.path.realpath(bootstrap.venv_python())}


def backup_status():
    repo = onnx_parakeet._repo(onnx_parakeet.DEFAULT_MODEL)
    runtime, folder = bool(native.runtime_version()), _speech_folder(repo)
    return {"ready": runtime and folder is not None, "runtime": runtime, "model": folder is not None,
            "engine": "Parakeet (ONNX)", "modelRepository": repo, "modelFolder": folder or hub.folders(repo)[0]}


def acoustic_status():
    model = ipa_model.status()
    espeak = programs.locate("espeak-ng")
    manager = programs.current_manager()
    espeak_line = programs.install_line(ESPEAK, manager)
    music = acoustic_performance.status()
    model["installed"] = model["installed"] and _has("ipa", lambda: True)
    music["installed"] = music["installed"] and _has("music-lyrics", lambda: True)
    return {"ready": bool(model["installed"] and model["runtime"] and espeak and music["installed"] and music["runtime"]),
            "model": model["installed"], "analyser": model["runtime"],
            "musicModel": music["installed"], "musicRuntime": music["runtime"],
            "musicRevision": music["revision"], "musicFolder": music["folder"],
            "analyserBundled": bool(os.environ.get("PROTOKE_PHONETIC_CLI")),
            "espeak": espeak, "espeakInstallable": bool(
                manager and ESPEAK.package_for(manager) and not programs.MANAGERS[manager]["needs_root"]),
            "espeakCommand": espeak_line, "revision": model["revision"],
            "modelFolder": str(ipa_model.managed_root())}


def separation_folder():
    return os.path.join(platform_support.cache_dir(), "models")


def _separation_models_ready():
    folder = separation_folder()
    return all(os.path.isfile(os.path.join(folder, name)) for name in uvr.MODELS.values())


def separation_status():
    runtime = _python_has("audio_separator")
    models = _separation_models_ready()
    return {"ready": runtime and models, "runtime": runtime, "model": models,
            "models": sorted(uvr.MODELS.values()), "modelFolder": separation_folder(),
            "restartNeeded": runtime and os.path.realpath(sys.executable)
            != os.path.realpath(bootstrap.venv_python())}


STATUS = {SPEECH: speech_status, BACKUP: backup_status, ACOUSTIC: acoustic_status, SEPARATION: separation_status}


def _download_speech(log, progress):
    repo, patterns = speech_model()
    if repo in hub.STORED and model_store.available():
        log("Downloading and verifying the speech model")
        model_store.install(hub.STORED[repo][0], progress)
        return
    code = ("import sys; from transcribe import hub; "
            "print(hub.pinned_snapshot(sys.argv[1], None if len(sys.argv) < 3 else sys.argv[2:]))")
    argv = [bootstrap.venv_python(), "-c", code, repo, *(patterns or [])]
    log(f"Downloading the pinned {repo} model")
    done = subprocess.run(argv, cwd=bootstrap.HERE, capture_output=True, text=True,
                          **programs.no_console())
    if done.returncode:
        detail = (done.stderr or done.stdout).strip().splitlines()
        raise RuntimeError(detail[-1] if detail else "The speech model download failed.")


def setup_speech(log, progress=lambda fraction, message: None):
    state = speech_status()
    missing = not _snapshot_ready(state["modelRepository"])
    if not state["runtime"] or missing and not model_store.available() and not _python_has("huggingface_hub"):
        for argv in bootstrap.engine_steps():
            failure = bootstrap.run(argv, log)
            if failure:
                raise RuntimeError(failure)
    else:
        log("Speech recognition runtime already installed")
    if missing:
        _download_speech(log, progress)
    else:
        log("Speech model already downloaded")


def setup_backup(log, progress=lambda fraction, message: None):
    if not model_store.available():
        raise RuntimeError("This Protoke build cannot install a second speech recogniser.")
    log("Downloading and verifying the speech model")
    model_store.install(*STORED[BACKUP], progress)


def setup_acoustic(log, progress=lambda fraction, message: None):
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
    if ipa_model.discover() is None or not _has("ipa", lambda: True):
        log("Downloading and verifying the 318 MB phoneme model")
        ipa_model.install(progress)
    else:
        log("Phoneme model already downloaded")
    if acoustic_performance.discover() is None or not _has("music-lyrics", lambda: True):
        log(f"Downloading and verifying the {acoustic_performance.SIZE_MB} MB music-lyrics model")
        acoustic_performance.install(log, progress)
    else:
        log("Music-lyrics model already downloaded")
    if not ipa_model.status()["runtime"] and not acoustic_performance.runtime():
        raise RuntimeError("This Protoke build has no native acoustic analyser. "
                           "Word timing from speech recognition remains available.")


def setup_separation(log, progress=lambda fraction, message: None):
    if not _python_has("audio_separator"):
        if not _python_has("onnx_asr"):
            steps = bootstrap.engine_steps(separation=True)
        else:
            steps = [[bootstrap.venv_python(), "-m", "pip", "install", "audio-separator[cpu]", "audioread"]]
        for argv in steps:
            failure = bootstrap.run(argv, log)
            if failure:
                raise RuntimeError(failure)
    else:
        log("Separation runtime already installed")
    if _separation_models_ready():
        log("Separation models already downloaded")
        return
    folder = separation_folder()
    os.makedirs(folder, exist_ok=True)
    code = ("import sys; from audio_separator.separator import Separator; "
            "s = Separator(model_file_dir=sys.argv[1]); "
            "[s.download_model_files(name) for name in sys.argv[2:]]")
    log("Downloading the separation models")
    done = subprocess.run([bootstrap.venv_python(), "-c", code, folder, *uvr.MODELS.values()],
                          capture_output=True, text=True, **programs.no_console())
    if done.returncode or not _separation_models_ready():
        detail = (done.stderr or done.stdout).strip().splitlines()
        raise RuntimeError(detail[-1] if detail else "The separation model download failed.")


SETUP = {SPEECH: setup_speech, BACKUP: setup_backup, ACOUSTIC: setup_acoustic, SEPARATION: setup_separation}


class Stopped(Exception):
    pass


def check(name, log):
    """Read the component's model files again and compare their checksums. Returns what to say when they are good."""
    names = _models(name)
    if not names or not model_store.available():
        raise RuntimeError("This Protoke build cannot check these files.")
    log("Reading the model files")
    rows = model_store.verify(*names).values()
    states = [row["state"] for row in rows]
    if "damaged" in states:
        raise RuntimeError("A model file is damaged. Press Set Up to replace it.")
    if "absent" in states:
        raise RuntimeError("A model file is missing. Press Set Up to install it.")
    if any(row.get("ownDamaged") for row in rows):
        return ("Protoke's own copy is damaged, and a good copy that other programs share is used instead. "
                "Remove Downloaded Files frees the space of the damaged one.")
    return "Every model file matches its checksum."


def remove(name):
    """Delete Protoke's own model files of this component. Shared copies, programs and packages stay."""
    if name not in STORED or not _models(name) or not model_store.available():
        raise ValueError("Protoke has no files of its own to remove here.")
    with _LOCK:
        if _JOBS.get(name, {}).get("running"):
            raise ValueError("Wait for the setup to finish, or stop it first.")
        model_store.remove(*_models(name))
        _JOBS.pop(name, None)
    return status(name)


def stop(name):
    """End a download. What arrived is kept for the next one."""
    with _LOCK:
        if name in _JOBS:
            _JOBS[name]["stop"].set()
    return status(name)


def status(name):
    with _LOCK:
        job = dict(_JOBS.get(name, {}))
    stored = _stored(_models(name))
    return {**STATUS[name](), "running": job.get("running", False),
            "log": job.get("log", [])[-12:], "error": job.get("error"), "note": job.get("note"),
            # Only while a download runs: package managers are left to finish.
            "progress": job.get("progress"), "message": job.get("message"),
            "canCheck": bool(stored), "removable": sum(row["removable"] for row in stored.values()),
            "partial": sum(row["partial"] for row in stored.values())}


def start(name, action="setup"):
    """Begin setting up or checking `name` in the background; a second press while it runs is ignored."""
    if name not in SETUP or action not in ("setup", "check"):
        raise ValueError(f"Unknown component {name!r}")
    with _LOCK:
        running = _JOBS.get(name, {}).get("running")
        if not running:
            job = _JOBS[name] = {"running": True, "log": [], "error": None, "started": time.time(), "stop": threading.Event()}
    if running:
        return status(name)

    def log(line):
        with _LOCK:
            job["log"].append(str(line))

    def progress(fraction, message):
        if job["stop"].is_set():
            raise Stopped
        with _LOCK:
            job["progress"] = fraction
            job["message"] = message or job.get("message")

    def work():
        try:
            if action == "check":
                job["note"] = check(name, log)
            else:
                SETUP[name](log, progress)
                importlib.invalidate_caches()  # newly installed packages become importable now
            log("Ready")
        except Stopped:
            job["note"] = "Stopped. What arrived is kept, and Set Up continues from there."
        except Exception as exc:  # noqa: BLE001 - shown to the person in Settings
            with _LOCK:
                job["error"] = str(exc)
        finally:
            with _LOCK:
                job["running"] = False
                job.pop("progress", None)

    threading.Thread(target=work, name=f"setup-{name}", daemon=True).start()
    return status(name)
