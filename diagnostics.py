"""Local support reports. Only registered events and typed capability data leave the session."""
from __future__ import annotations

from collections import deque
from datetime import datetime, timezone
from functools import lru_cache
import importlib.metadata
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import threading
import time
import uuid
from zipfile import ZIP_DEFLATED, ZipFile

import lyric_sync
import platform_support

EVENTS = {
    "SESSION.PREVIOUS_TERMINATION": ("desktop", "startup", "A previous session ended unexpectedly."),
    "PREPARE.FAILED": ("backend", "prepare", "Track preparation failed."),
    "PROJECT.INVALID": ("backend", "project", "A project or asset could not be opened."),
    "MODEL.UNAVAILABLE": ("backend", "recognition", "A required speech or separation model is unavailable."),
    "RENDER.STARTED": ("compositor", "compose", "Composition started."),
    "RENDER.DEVICE_LOST": ("compositor", "compose", "The graphics device was lost."),
    "RENDER.SHADER": ("compositor", "compose", "The graphics shader failed validation or compilation."),
    "RENDER.MEMORY": ("compositor", "compose", "The graphics memory or allocation budget was exceeded."),
    "RENDER.FAILED": ("compositor", "compose", "Composition failed."),
    "RENDER.COMPATIBILITY": ("backend", "compose", "The compatibility renderer was selected."),
    "ENCODE.FALLBACK": ("ffmpeg", "encode", "Software encoding was selected after hardware encoding failed."),
    "ENCODE.FAILED": ("ffmpeg", "encode", "Video encoding failed."),
    "ENCODE.CANCELLED": ("desktop", "encode", "Video export was cancelled."),
    "ENCODE.COMPLETED": ("desktop", "encode", "Video export completed."),
    "PREVIEW.OPENED": ("compositor", "preview", "Prepared composition preview."),
    "PREVIEW.RENDER_FAILED": ("desktop", "preview", "Live preview stopped. Reopen it to try a fresh device."),
    "FIXTURE.FAILED": ("desktop", "fixture", "A built-in qualification check failed."),
}
RENDERERS = {"metal", "webgpu", "compatibility"}
ENCODERS = {"h264_mf", "h264_vaapi", "h264_nvenc", "hevc_mf", "hevc_vaapi", "hevc_nvenc",
            "libx264", "h264_videotoolbox", "hevc_videotoolbox"}
EFFECTS = {"image", "text", "visor", "waveform", "solid", "particles", "video", "mask",
           "frame-warp", "vhs", "extreme-strobe"}
TOKEN = re.compile(r"[0-9a-f]{32}")
STAMP = re.compile(r"session-[0-9a-f]{32}\.json")
PUBLIC_TEXT = re.compile(r"[A-Za-z0-9 ._()+@-]{1,120}")
SUPPORT_FIELDS = {
    "expected": "Expected behaviour", "actual": "Actual behaviour", "steps": "Steps to reproduce",
    "reproducible": "Reproducible", "newProject": "Reproduces in a new project",
    "fixture": "Reproduces with the built-in fixture",
}


def tag(value):
    return value if isinstance(value, str) and PUBLIC_TEXT.fullmatch(value) else None


def version(value):
    match = re.match(r"[0-9]+(?:\.[0-9]+){0,4}", value or "")
    return match.group() if match else None


def event_record(code, dimensions=None, renderer=None, encoder=None, cause=None):
    component, stage, message = EVENTS[code]
    event = {"code": code, "component": component, "stage": stage, "message": message,
             "time": datetime.now(timezone.utc).isoformat(timespec="seconds")}
    if renderer in RENDERERS:
        event["renderer"] = renderer
    if encoder in ENCODERS:
        event["encoder"] = encoder
    if cause in EVENTS:
        event["causedBy"] = cause
    if dimensions and len(dimensions) == 3 and all(type(v) is int and 0 < v <= 8192 for v in dimensions):
        event["width"], event["height"], event["fps"] = dimensions
    return event


def load_events(path):
    try:
        # Regenerate even local logs through the current allowlist.
        data = json.loads(path.read_bytes())
        return data.get("active") is True, [event_record(
            entry["code"], [entry.get(k) for k in ("width", "height", "fps")], entry.get("renderer"),
            entry.get("encoder"), entry.get("causedBy")) | {
                "time": entry["time"] if re.fullmatch(r"[0-9T:+-]{25}", entry.get("time", "")) else None}
            for entry in data.get("events", [])[-64:] if entry.get("code") in EVENTS]
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return False, []


class Session:
    def __init__(self, directory):
        self.directory = Path(directory)
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.events = deque(maxlen=64)
        self.snapshots = {}
        self.lock = threading.RLock()
        self.id = uuid.uuid4().hex
        self.log = self.directory / f"session-{self.id}.json"
        self.marker = self.log.with_suffix(".lock")
        self.handle = self.marker.open("w+b")
        self.handle.write(b"0")
        self.handle.flush()
        self.lock_file(self.handle)
        self.previous = []
        self.recovery = False
        cutoff = time.time() - 7 * 86400
        logs = sorted((p for p in self.directory.iterdir() if STAMP.fullmatch(p.name)),
                      key=lambda p: p.stat().st_mtime, reverse=True)
        loaded_previous = False
        for index, log in enumerate(logs):
            closed = self.unlocked(log.with_suffix(".lock"))
            if not closed:
                continue
            if index >= 12 or log.stat().st_mtime < cutoff:
                log.unlink(missing_ok=True)
                log.with_suffix(".lock").unlink(missing_ok=True)
            elif not loaded_previous:
                loaded_previous = True
                self.recovery, self.previous = load_events(log)
                if self.recovery:
                    lyric_sync.write_json(log, {"active": False, "events": self.previous})
        if self.recovery:
            self.event("SESSION.PREVIOUS_TERMINATION")
        else:
            self.persist(True)

    @staticmethod
    def lock_file(handle):
        handle.seek(0)
        if os.name == "nt":
            import msvcrt
            msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def unlocked(self, marker):
        try:
            with marker.open("r+b") as handle:
                self.lock_file(handle)
            return True
        except FileNotFoundError:
            return True
        except OSError:
            return False

    def persist(self, active):
        lyric_sync.write_json(self.log, {"active": active, "events": list(self.events)})

    def event(self, code, **details):
        with self.lock:
            self.events.append(event_record(code, **details))
            try:
                self.persist(True)
            except OSError:
                # Device or disk failure can make even local logs unavailable.
                pass

    def close(self):
        with self.lock:
            try:
                self.persist(False)
            finally:
                self.handle.close()
                self.marker.unlink(missing_ok=True)

    def remember_project(self, manifest):
        try:
            lyric_sync.write_json(self.directory / "last-project.json", {"folder": str(Path(manifest).resolve().parent)})
        except OSError:
            pass

    def recent_project(self):
        try:
            saved = json.loads((self.directory / "last-project.json").read_bytes())
            folder = Path(saved["folder"])
            return folder if (folder / "Protoke.project.json").is_file() else None
        except (OSError, ValueError, KeyError, TypeError):
            return None

    def snapshot(self, capabilities, dependencies, fixture=None):
        device = capabilities.get("renderer") or {}
        with self.lock:
            events = list(self.events)
            last_renderer = next((e.get("renderer") for e in reversed(events) if "renderer" in e), None)
            last_encoder = next((e.get("encoder") for e in reversed(events) if "encoder" in e), None)
            capabilities = {
                "backend": capabilities.get("backend") if capabilities.get("backend") in RENDERERS else None,
                "ready": capabilities.get("ready") is True,
                "device": {key: tag(device.get(key)) for key in ("name", "backend", "deviceType", "driver", "driverInfo")},
                "software": device.get("software") is True,
                "offscreen": capabilities.get("offscreen") is True,
                "directPreview": capabilities.get("interactiveSurface") is True,
                "persistentPreview": capabilities.get("persistentPreview") is True,
                "livePatch": capabilities.get("livePatch") is True,
                "directEncoding": capabilities.get("directEncoding") is True,
                "maxSize": int(capabilities.get("maxSize") or 0) if isinstance(capabilities.get("maxSize"), int) else None,
                "supportedLayers": [name for name in capabilities.get("layers", []) if name in EFFECTS],
                "compatibilityEffects": [name for name in capabilities.get("unavailable", []) if name in EFFECTS],
                "coverageTransports": [name for name in capabilities.get("coverageTransports", [])
                                       if name in {"tiles", "atlas"}] or ["atlas"],
            }
            report = {"schema": "protoke-diagnostic", "version": 1,
                      "application": application_info(),
                      "system": {"os": tag(platform.system()), "release": version(platform.mac_ver()[0] or platform.release()),
                                 "architecture": tag(platform.machine()), "physicalMemoryMiB": physical_memory()},
                      "graphics": capabilities, "dependencies": dependencies, "selectedRenderer": last_renderer,
                      "selectedEncoder": last_encoder, "events": events, "previousEvents": self.previous,
                      "previousUnexpectedTermination": self.recovery}
            if fixture is not None:
                report["fixture"] = fixture
            summary = format_summary(report)
            ident = uuid.uuid4().hex
            self.snapshots[ident] = (report, summary)
            while len(self.snapshots) > 8:
                self.snapshots.pop(next(iter(self.snapshots)))
            return {"snapshot": ident, "summary": summary, "report": report, "reportJSON": dump(report),
                    "recoveryAvailable": self.recent_project() is not None}

    def save(self, ident, target, *, description=None):
        if not isinstance(ident, str) or not TOKEN.fullmatch(ident):
            raise ValueError("Open a diagnostic preview before saving.")
        with self.lock:
            if ident not in self.snapshots:
                raise ValueError("Refresh the diagnostic preview before saving.")
            report, summary = self.snapshots[ident]
        target = Path(target)
        if target.suffix.casefold() != ".zip":
            raise ValueError("Choose a new ZIP filename.")
        with target.open("xb") as file:
            try:
                with ZipFile(file, "w", ZIP_DEFLATED) as archive:
                    archive.writestr("diagnostic.json", dump(report))
                    archive.writestr("summary.txt", summary)
                    archive.writestr("reproduction.md", reproduction(report, description))
            except BaseException:
                file.close()
                target.unlink(missing_ok=True)
                raise


def dump(document):
    return json.dumps(document, indent=2, ensure_ascii=False) + "\n"


@lru_cache(maxsize=1)
def application_info():
    here = Path(__file__).parent
    try:
        manifest = json.loads((here / "build-info.json").read_bytes())
    except (OSError, ValueError):
        manifest = {}
    return {"name": "Protoke", "version": version(manifest.get("version")) or "0.2.0",
            "variant": tag(manifest.get("variant")) or "source",
            "commit": manifest.get("commit") if re.fullmatch(r"[0-9a-f]{40}", manifest.get("commit", "")) else None}


def physical_memory():
    if hasattr(os, "sysconf"):
        try:
            return os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") // (1024 * 1024)
        except (ValueError, OSError):
            pass
    return None


@lru_cache(maxsize=4)
def dependency_info(ffmpeg, model_ready, model_version):
    ffmpeg_version = None
    if ffmpeg:
        try:
            proc = subprocess.run([ffmpeg, "-version"], capture_output=True, timeout=4)
            match = re.match(rb"ffmpeg version ([0-9]+(?:\.[0-9]+){0,3})", proc.stdout)
            ffmpeg_version = match[1].decode() if match else None
        except (OSError, subprocess.SubprocessError):
            pass
    installed = {"Python": platform.python_version(), "FFmpeg": ffmpeg_version}
    for name in ("numpy", "onnxruntime", "onnxruntime-silicon"):
        try:
            installed[name] = version(importlib.metadata.version(name))
        except importlib.metadata.PackageNotFoundError:
            installed[name] = None
    return {"tools": installed, "phoneticModel": {"available": model_ready, "revision": tag(model_version)}}


def format_summary(report):
    app, host, graphics = (report[key] for key in ("application", "system", "graphics"))
    name = graphics["device"].get("name") or "unavailable"
    backend = graphics["device"].get("backend") or graphics["backend"] or "unavailable"
    lines = [f"Protoke {app['version']} ({app['variant']})", f"{host['os']} {host['release']} · {host['architecture']}",
             f"Graphics · {name} ({backend}{', software' if graphics['software'] else ''})",
             f"Selected compositor · {report['selectedRenderer'] or 'pending'}",
             f"Selected encoder · {report['selectedEncoder'] or 'pending'}"]
    if report["previousUnexpectedTermination"]:
        lines += ["Previous desktop session ended unexpectedly."]
    lines += [f"{entry['code']} · {entry['message']}" for entry in report["events"][-8:]]
    return "\n".join(lines) + "\n"


def reproduction(report, description=None):
    lines = ["# Protoke support report"]
    for key, title in SUPPORT_FIELDS.items():
        value = (description or {}).get(key)
        lines.extend(["", f"## {title}", value[:4000] if isinstance(value, str) else ""])
    lines.extend(["", "## Renderer, encoder and errors", format_summary(report),
                  "## Diagnostic bundle", "See diagnostic.json for the complete structured data."])
    return "\n".join(lines) + "\n"


def session_directory():
    return Path(os.environ.get("PROTOKE_DIAGNOSTICS_ROOT") or Path(platform_support.config_dir()) / "diagnostics")
