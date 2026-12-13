#!/usr/bin/env python3
"""Fail when the source tree contains common publication hazards."""

from __future__ import annotations

import compileall
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import unittest


ROOT = Path(__file__).resolve().parent.parent
EXCLUDED_DIRS = {".git", ".venv", "venv", "__pycache__", ".build", ".swiftpm", "dist"}
GENERATED_SUFFIXES = {
    ".aiff", ".ass", ".bin", ".ckpt", ".flac", ".m4a", ".mov", ".mp3",
    ".mp4", ".onnx", ".ogg", ".pt", ".pth", ".safetensors", ".srt", ".wav",
}
TEXT_SUFFIXES = {
    ".command", ".css", ".html", ".js", ".json", ".md", ".py", ".sh",
    ".toml", ".txt", ".yaml", ".yml",
}
#: The one place media is deliberately published rather than accidentally
#: committed: the project page needs a clip of what the tool produces, and a
#:1.7 MB MP4 beside the page beats depending on a third-party player. Kept
#: deliberately narrow — one directory, one extension list, and a budget — so
#: the rule still catches every stray render everywhere else.
PUBLISHED_MEDIA_DIR = "docs"
PUBLISHED_MEDIA_SUFFIXES = {".mp4", ".webm"}
PUBLISHED_MEDIA_BUDGET = 8 * 1024 * 1024

PRIVATE_PATHS = [
    re.compile(r"/(?:Users|home)/[A-Za-z0-9._-]+/"),
    re.compile(r"/Volumes/[A-Za-z0-9._ -]+/"),
    re.compile(r"/private/(?:tmp|var)/"),
]
SECRET_PATTERNS = [
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
    re.compile(r"\bgh[opsu]_[A-Za-z0-9]{30,}\b"),
    re.compile(r"\bsk-[A-Za-z0-9_-]{24,}\b"),
]


def files():
    for folder, directories, filenames in os.walk(ROOT):
        parent = Path(folder)
        excluded = EXCLUDED_DIRS | ({"bin", "obj"} if "windows" in parent.relative_to(ROOT).parts else set())
        directories[:] = [name for name in directories if name not in excluded]
        yield from (parent / name for name in filenames if name != ".git")


def published_media(path: Path) -> bool:
    """Is this one of the page's own deliberately published media files?"""
    rel = path.relative_to(ROOT)
    return (rel.parts[0] == PUBLISHED_MEDIA_DIR
            and path.suffix.lower() in PUBLISHED_MEDIA_SUFFIXES)


def source_audit() -> list[str]:
    failures: list[str] = []
    self_path = Path(__file__).resolve()
    published = 0
    for path in files():
        rel = path.relative_to(ROOT)
        if path.stat().st_size > 5 * 1024 * 1024:
            failures.append(f"{rel}: file exceeds 5 MiB")
        if path.suffix.lower() in GENERATED_SUFFIXES:
            if published_media(path):
                published += path.stat().st_size
            else:
                failures.append(f"{rel}: generated/media/model artifact")
        if path == self_path or path.suffix.lower() not in TEXT_SUFFIXES:
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            failures.append(f"{rel}: text-like file is not UTF-8")
            continue
        for pattern in PRIVATE_PATHS:
            if pattern.search(text):
                failures.append(f"{rel}: contains a private absolute path")
                break
        for pattern in SECRET_PATTERNS:
            if pattern.search(text):
                failures.append(f"{rel}: contains a likely secret")
                break
    if published > PUBLISHED_MEDIA_BUDGET:
        failures.append(
            f"{PUBLISHED_MEDIA_DIR}/ media is {published / 1048576:.1f} MiB, "
            f"over the {PUBLISHED_MEDIA_BUDGET / 1048576:.0f} MiB budget")
    return failures


def shell_audit() -> list[str]:
    failures = []
    for path in files():
        if path.suffix in {".sh", ".command"}:
            result = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True)
            if result.returncode:
                failures.append(f"{path.relative_to(ROOT)}: {result.stderr.strip()}")
    return failures


def javascript_audit() -> list[str]:
    node = shutil.which("node")
    if not node:
        print("note: node not found; JavaScript syntax check skipped")
        return []
    failures = []
    for path in files():
        if path.suffix == ".js":
            result = subprocess.run([node, "--check", str(path)], capture_output=True, text=True)
            if result.returncode:
                failures.append(f"{path.relative_to(ROOT)}: {result.stderr.strip()}")
    return failures


def tests_pass() -> bool:
    # Running this file from scripts/ does not add the checkout to sys.path.
    # Load modules from the audited tree even if another copy is installed.
    sys.path.insert(0, str(ROOT))
    suite = unittest.defaultTestLoader.discover(str(ROOT / "tests"))
    return unittest.TextTestRunner(verbosity=1).run(suite).wasSuccessful()


def main() -> int:
    failures = source_audit() + shell_audit() + javascript_audit()
    for path in files():
        if path.suffix == ".py" and not compileall.compile_file(path, quiet=1):
            failures.append(f"{path.relative_to(ROOT)}: Python compilation failed")
    if not tests_pass():
        failures.append("unit tests failed")
    if failures:
        print("release check failed:", file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    count = sum(1 for _ in files())
    print(f"release check passed ({count} files audited)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
