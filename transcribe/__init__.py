"""Transcription engine seam.

``probe()`` is the single source of truth for which engines exist on this
machine. Nothing else in the tool hard-codes a transcriber, so adding or
removing a backend is a change in one place, and the UI can only ever offer
engines that will actually run.
"""

from __future__ import annotations

from . import hub
from .base import (EngineFailed, EngineUnavailable, TranscriptionEngine, existing_transcript,
                   normalise_words, words_from_payload)
from .macwhisper import MacWhisperEngine
from .mlx_parakeet import MlxParakeetEngine
from .onnx_parakeet import OnnxParakeetEngine
from .whisper_engine import FasterWhisperEngine


ENGINES = (MlxParakeetEngine, OnnxParakeetEngine, MacWhisperEngine,
           FasterWhisperEngine)

AUTOMATIC = "auto"

__all__ = ["ENGINES", "AUTOMATIC", "EngineFailed", "EngineUnavailable", "TranscriptionEngine",
           "probe", "resolve", "remembered", "create", "transcribe", "existing_transcript",
           "normalise_words", "words_from_payload", "install_summary"]


def ordered():
    """Every engine, best automatic choice first. The other Parakeet comes
    first when only its weights are here: Automatic does not download
    gigabytes, or fail offline, while it can recognise the song already."""
    engines = sorted(ENGINES, key=lambda engine: engine.priority)
    mlx, onnx = engines.index(MlxParakeetEngine), engines.index(OnnxParakeetEngine)
    if mlx < onnx and MlxParakeetEngine.needs_download() and not OnnxParakeetEngine.needs_download() \
            and OnnxParakeetEngine.availability()[0]:
        engines.insert(mlx, engines.pop(onnx))
    return engines


def probe():
    """Describe every engine, best automatic choice first."""
    return [engine.describe() for engine in ordered()]


def available():
    """Just the engine classes that can run here, in preference order."""
    return [engine for engine in ordered() if engine.availability()[0]]


def resolve(name=AUTOMATIC):
    """Engine class for a name, or the best available one for 'auto'."""
    if name and name != AUTOMATIC:
        for engine in ENGINES:
            if engine.name == name:
                return engine
        raise EngineUnavailable(f"Unknown transcription engine {name!r}")
    usable = available()
    if not usable:
        waiting = any(engine.availability()[1] == hub.NOT_INSTALLED for engine in (MlxParakeetEngine, OnnxParakeetEngine))
        raise EngineUnavailable("The speech model is not installed. Set up speech recognition in Settings, or supply a "
                                "timed JSON file beside each audio track." if waiting else install_summary())
    return usable[0]


def candidates(name=AUTOMATIC):
    """Engine names to try in order: a chosen engine only, or for 'auto' every
    Parakeet that can run here, so one that fails does not end the work."""
    first = resolve(name)
    if name and name != AUTOMATIC:
        return [first.name]
    return [first.name, *(engine.name for engine in available()
                          if engine is not first and engine in (MlxParakeetEngine, OnnxParakeetEngine))]


def remembered(name=AUTOMATIC):
    """Engine names whose saved words count for a song, best first. For 'auto'
    that is every Parakeet, also one that cannot run now: removing a model
    must not take away the words it already recognised."""
    if name and name != AUTOMATIC:
        return [resolve(name).name]
    try:
        names = candidates()
    except EngineUnavailable:
        names = []
    parakeets = [engine.name for engine in (MlxParakeetEngine, OnnxParakeetEngine)]
    known = [name for name in names if name in parakeets]
    return [*known, *(name for name in parakeets if name not in known), *(name for name in names if name not in parakeets)]


#: The Python release the app's MLX recogniser was compared with. Songs it
#: recognised keep those words: corrections made by hand belong to them.
EARLIER_MLX = {"parakeet-mlx": "0.8.1", "mlx": "0.32.5"}


def earlier_identities(engine, command=None):
    """Fingerprints of results by the same model that are as good as a new one:
    from before the app had its own recogniser, or from a song it failed on."""
    if "native" not in cache_identity(engine, command)["runtime"]:
        return []
    python = cache_identity(engine, command, packages=True)
    found = [python] if all(python["runtime"].values()) else []
    if engine == MlxParakeetEngine.name and python["runtime"] != EARLIER_MLX:
        found.append({**python, "runtime": EARLIER_MLX})
    return found


def cache_identity(engine, command=None, packages=False):
    """Fingerprint machine-local automatic output, separate from authored transcripts.

    `packages` names the Python packages also when the app's own tool is here.
    """
    import importlib.metadata
    import platform
    from . import mlx_parakeet, native, onnx_parakeet, whisper_engine

    providers = {
        MlxParakeetEngine.name: (mlx_parakeet.DEFAULT_MODEL, "parakeet-mlx", "mlx"),
        OnnxParakeetEngine.name: (onnx_parakeet.DEFAULT_MODEL, "onnx-asr", "onnxruntime"),
        FasterWhisperEngine.name: (whisper_engine.DEFAULT_MODEL, "faster-whisper", "ctranslate2"),
    }
    model, *modules = providers.get(engine, (None,))
    if engine == OnnxParakeetEngine.name:
        model = hub.REVISIONS.get(onnx_parakeet._repo(model), model)
    elif engine == MlxParakeetEngine.name:
        model = hub.REVISIONS.get(model, model)
    installed = {}
    for package in modules:
        try:
            installed[package] = importlib.metadata.version(package)
        except importlib.metadata.PackageNotFoundError:
            installed[package] = None
    if packages:
        pass
    elif engine == OnnxParakeetEngine.name and (version := native.runtime_version()):
        installed = {"native": version}
    elif engine == MlxParakeetEngine.name and (version := native.mlx_version()):
        installed = {"native": version}
    return {"contract": 1, "engine": engine, "model": model, "runtime": installed,
            "platform": platform.system(), "architecture": platform.machine(),
            "command": command if engine == MacWhisperEngine.name else None}


def create(name=AUTOMATIC, **options):
    """Instantiate an engine, raising EngineUnavailable with a usable reason."""
    engine = resolve(name)
    ready, reason = engine.availability()
    if reason == hub.NOT_INSTALLED:
        raise EngineUnavailable(f"{engine.label} is not available. {reason}")
    if not ready:
        raise EngineUnavailable(
            f"{engine.label} is not available: {reason}. "
            f"Install it with: {engine.install_hint}")
    return engine(**options)


def transcribe(audio_path, name=AUTOMATIC, progress=None, **options):
    """Word records for one audio file using the chosen or best engine."""
    engine = create(name, **options)
    return normalise_words(engine.transcribe(audio_path, progress=progress))


def install_summary():
    """What to install when nothing is available — the portable one first."""
    return ("No transcription engine is installed. Install the portable "
            "default with:  pip install 'onnx-asr[cpu,hub]'  — or supply a "
            "timed JSON file beside each audio track.")
