"""Parakeet through MLX — the Apple silicon fast path.

Same model family as the ONNX engine, but running on the Mac's unified memory
and GPU. Only ever available on Apple silicon, so it is an accelerator for one
platform rather than the portable default. The app's own tool runs it; the
`parakeet-mlx` package is the reference and takes over if the tool cannot.
"""

from __future__ import annotations

import array
import importlib.util
import inspect
import os
import platform
import sys

import audio_decode
from . import hub
from . import native
from .base import EngineFailed, EngineUnavailable, TranscriptionEngine, normalise_words


DEFAULT_MODEL = "mlx-community/parakeet-tdt-0.6b-v2"
CHUNK_SECONDS = 60.0
OVERLAP_SECONDS = 8.0


class MlxParakeetEngine(TranscriptionEngine):
    name = "mlx-parakeet"
    label = "Parakeet (MLX)"
    detail = "Apple silicon only · fastest on this Mac"
    install_hint = "pip install parakeet-mlx"
    priority = 10

    @classmethod
    def availability(cls):
        if sys.platform != "darwin" or platform.machine() != "arm64":
            return False, "Requires Apple silicon"
        # The app's own recogniser needs only the weights, or the means to fetch them.
        if native.mlx_version():
            if hub.can_fetch(DEFAULT_MODEL) or not cls.needs_download():
                return True, ""
            return False, hub.NOT_INSTALLED
        return cls._packages()

    @classmethod
    def needs_download(cls):
        return hub.installed(DEFAULT_MODEL, _complete) is None

    @staticmethod
    def _packages():
        """Whether the Python runtime is installed: the fallback engine."""
        if importlib.util.find_spec("parakeet_mlx") is None:
            return False, "parakeet-mlx is not installed"
        return True, ""

    def __init__(self, ffmpeg=None, model=DEFAULT_MODEL, **_ignored):
        available, reason = self.availability()
        if not available:
            raise EngineUnavailable(reason)
        self.model_name = model or DEFAULT_MODEL
        self.ffmpeg = ffmpeg

    def transcribe(self, audio_path, progress=None):
        if native.mlx_version():
            def report(fraction, message):
                if progress:
                    progress(max(0.0, min(1.0, fraction)), message)

            report(0.02, "Decoding audio")
            samples = _samples(audio_path, self.ffmpeg)
            report(0.06, f"Loading {self.model_name}")
            folder = hub.installed(self.model_name, _complete) or hub.fetch(self.model_name)
            try:
                return native.transcribe_mlx(samples, folder, report)
            except native.NativeFailure as exc:
                ready, _ = self._packages()
                if not ready:
                    raise EngineFailed(f"Speech recognition failed: {exc}") from exc
                self.fell_back = True
                report(0.06, f"The app's recogniser failed ({exc}). Using the Python engine.")
        return self._python(audio_path, progress)

    def _python(self, audio_path, progress=None):
        from parakeet_mlx import from_pretrained

        if progress:
            progress(0.06, f"Loading {self.model_name}")
        model = from_pretrained(hub.installed(self.model_name, _complete) or hub.fetch(self.model_name) or self.model_name)
        if progress:
            progress(0.15, "Transcribing with MLX")

        def chunk_progress(position, total):
            if progress and total:
                # The engine calls this just before each chunk is decoded.
                progress(0.15 + 0.75 * position / total, "Recognising the next section")

        parameters = inspect.signature(model.transcribe).parameters
        options = {}
        if "chunk_duration" in parameters and "overlap_duration" in parameters:
            options.update(chunk_duration=CHUNK_SECONDS, overlap_duration=OVERLAP_SECONDS)
            if "chunk_callback" in parameters:
                options["chunk_callback"] = chunk_progress
        result = model.transcribe(audio_path, **options)

        words = []
        for sentence in getattr(result, "sentences", []) or []:
            for token in getattr(sentence, "tokens", []) or []:
                words.append({"text": getattr(token, "text", ""),
                              "start": getattr(token, "start", 0.0),
                              "end": getattr(token, "end", 0.0)})
        if progress:
            progress(1.0, f"Transcribed {len(words)} words")
        return normalise_words(_join_subwords(words))


def _complete(folder):
    return hub.holds(folder, ("config.json", "model.safetensors"), DEFAULT_MODEL)


def _samples(audio_path, ffmpeg):
    """What parakeet-mlx decodes for itself: 16-bit samples, as floats."""
    try:
        whole = array.array("h", audio_decode.decode(audio_path, ffmpeg, 16000, "s16"))
    except audio_decode.DecodeError as exc:
        raise RuntimeError(f"Could not decode {audio_path} for transcription. {exc}".strip()) from exc
    if sys.byteorder != "little":
        whole.byteswap()
    return array.array("f", (value / 32768.0 for value in whole))


def _join_subwords(words):
    """parakeet-mlx emits sub-word tokens with a leading space on word starts."""
    joined = []
    for word in words:
        raw = str(word.get("text", ""))
        text = raw.replace("▁", " ")
        if not text.strip():
            continue
        if joined and not (text.startswith(" ") or raw.startswith("▁")):
            joined[-1]["text"] += text.strip()
            joined[-1]["end"] = word["end"]
        else:
            joined.append({"text": text.strip(),
                           "start": word["start"], "end": word["end"]})
    return joined
