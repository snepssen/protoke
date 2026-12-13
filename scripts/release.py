#!/usr/bin/env python3
"""Build and inspect portable Protoke packages and stage a draft-release bundle."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import zipfile

ROOT = Path(__file__).resolve().parents[1]
TARGETS = {
    "macos-arm64": ("Protoke.app/Contents/MacOS/ProtokeMac", "Protoke.app/Contents/Resources/Backend/app.py"),
    "macos-x64": ("Protoke.app/Contents/MacOS/ProtokeMac", "Protoke.app/Contents/Resources/Backend/app.py"),
    "windows-x64": ("App/Protoke.Windows.exe", "App/protoke-render.exe", "Backend/app.py", "Run-Protoke.cmd"),
    "linux-x64": ("App/ProtokeGTK", "App/protoke-render", "Backend/app.py", "Run-Protoke.sh"),
}
COMMON = {"LICENSE", "THIRD-PARTY-NOTICES.md", "GETTING-STARTED.md", "BUILD.json", "sbom.cdx.json"}
MEDIA = {".onnx", ".safetensors", ".pt", ".pth", ".ckpt", ".wav", ".mp3", ".mp4", ".woff", ".woff2"}
VERSION = re.compile(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z")


def run(*args, capture=False, env=None):
    if capture:
        return subprocess.check_output(args, cwd=ROOT, text=True, env=env).strip()
    subprocess.run(args, cwd=ROOT, check=True, env=env)


def version():
    value = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]
    if not VERSION.fullmatch(value):
        raise ValueError(f"{value!r} must be a stable MAJOR.MINOR.PATCH package version.")
    return value


def name(target):
    ext = "tar.gz" if target.startswith("linux") else "zip"
    return f"Protoke-{version()}-{target}.{ext}"


def copy_backend(dest, variant=None):
    dest.mkdir()
    for path in sorted(ROOT.glob("*.py")):
        shutil.copy2(path, dest / path.name)
    for filename in ("index.html", "requirements.txt", "LICENSE"):
        shutil.copy2(ROOT / filename, dest / filename)
    for module in ("separate", "transcribe", "workshop"):
        directory = dest / module
        directory.mkdir()
        for source in sorted((ROOT / module).glob("*.py")):
            shutil.copy2(source, directory / source.name)
    if variant:
        write_json(dest / "build-info.json", {"version": version(), "commit": get_revision(), "variant": variant})


def write_text(path, data):
    path.write_text(data, encoding="utf-8")


def write_json(path, data):
    write_text(path, json.dumps(data, ensure_ascii=False, indent=2) + "\n")


def get_revision():
    return run("git", "rev-parse", "HEAD", capture=True)


def platform_checks(target):
    machine = platform.machine().lower()
    expected = "arm64" if target.endswith("arm64") else "x64"
    actual = {"arm64": "arm64", "aarch64": "arm64", "x86_64": "x64", "amd64": "x64"}.get(machine)
    host = {"Darwin": "macos", "Windows": "windows", "Linux": "linux"}.get(platform.system())
    if not host or target != f"{host}-{actual}" or actual != expected:
        raise ValueError(f"Build {target} on its native runner. Current host is {platform.system()} {machine}.")


def macos(stage):
    identity = os.getenv("PROTOKE_CODESIGN_IDENTITY", "-")
    profile = os.getenv("PROTOKE_NOTARY_PROFILE")
    if profile and identity == "-":
        raise ValueError("Notarization requires a Developer ID signing identity.")
    # Standard archives keep the acoustic runtime optional.
    env = dict(os.environ)
    env.pop("PROTOKE_ONNX_PACKAGE", None)
    run("bash", "macos/build.sh", env=env)
    app = stage / "Protoke.app"
    run("ditto", ROOT / "macos/dist/Protoke.app", app)
    plist = app / "Contents/Info.plist"
    run("plutil", "-remove", "ProtokeDevelopmentRoot", plist)
    run("plutil", "-insert", "CFBundleShortVersionString", "-string", version(), plist)
    run("plutil", "-insert", "CFBundleVersion", "-string", version(), plist)
    opts = ["--options", "runtime", "--timestamp"] if identity != "-" else []
    for executable in sorted((app / "Contents/MacOS").iterdir()):
        run("codesign", "--force", "--sign", identity, *opts, executable)
    run("codesign", "--force", "--sign", identity, *opts, app)
    run("codesign", "--verify", "--deep", "--strict", app)
    signature = "ad-hoc" if identity == "-" else "developer-id"
    if profile:
        with tempfile.TemporaryDirectory() as work:
            submission = Path(work) / "notarization.zip"
            run("ditto", "-c", "-k", "--keepParent", app, submission)
            run("xcrun", "notarytool", "submit", submission, "--keychain-profile", profile, "--wait")
        run("xcrun", "stapler", "staple", app)
        run("xcrun", "stapler", "validate", app)
        signature = "developer-id-notarized"
    return signature, run("swift", "--version", capture=True)


def bundle_portable_renderer(stage):
    filename = "protoke-render.exe" if os.name == "nt" else "protoke-render"
    if configured := os.environ.get("PROTOKE_PORTABLE_BINARY"):
        binary = Path(configured)
    else:
        env = os.environ.copy()
        env["CARGO_TARGET_DIR"] = str(stage.parent / "portable-target")
        run("cargo", "build", "--release", "--locked", "--manifest-path", ROOT / "portable/Cargo.toml", env=env)
        binary = Path(env["CARGO_TARGET_DIR"]) / "release" / filename
    if not binary.is_file():
        raise ValueError(f"Portable renderer artifact is missing at {binary}.")
    destination = stage / "App" / filename
    shutil.copy2(binary, destination)
    destination.chmod(0o755)
    shutil.copy2(ROOT / "portable/Cargo.lock", stage / "PORTABLE-CARGO.lock")


def windows(stage):
    copy_backend(stage / "Backend", "windows-x64")
    run("dotnet", "publish", ROOT / "windows/Protoke.Windows/Protoke.Windows.csproj",
        "-c", "Release", "-r", "win-x64", "--self-contained", "false",
        "-p:Version=" + version(), "-o", stage / "App")
    bundle_portable_renderer(stage)
    write_text(stage / "Run-Protoke.cmd",
               '@echo off\nsetlocal\nset "PROTOKE_BACKEND=%~dp0Backend"\n"%~dp0App\\Protoke.Windows.exe" %*\n')
    thumbprint = os.getenv("PROTOKE_AUTHENTICODE_THUMBPRINT")
    if thumbprint:
        run("signtool", "sign", "/sha1", thumbprint, "/fd", "SHA256", "/tr",
            "http://timestamp.digicert.com", "/td", "SHA256", stage / "App/Protoke.Windows.exe")
        run("signtool", "verify", "/pa", stage / "App/Protoke.Windows.exe")
    return "authenticode" if thumbprint else "unsigned", run("dotnet", "--version", capture=True)


def linux(stage):
    for query in (("--atleast-version=4.4", "gtk4"), ("--exists", "gstreamer-1.0", "libcurl")):
        run("pkg-config", *query)
    opts = ["swift", "build", "--package-path", ROOT / "linux", "-c", "release", "--static-swift-stdlib"]
    run(*opts, "--product", "ProtokeGTK")
    bin_path = Path(run(*opts, "--show-bin-path", capture=True)) / "ProtokeGTK"
    shared = run("ldd", bin_path, capture=True)
    if "libswift" in shared or "not found" in shared:
        raise ValueError(f"The Linux binary has a shared Swift runtime or a missing library:\n{shared}")
    (stage / "App").mkdir()
    shutil.copy2(bin_path, stage / "App/ProtokeGTK")
    bundle_portable_renderer(stage)
    copy_backend(stage / "Backend", "linux-" + platform.machine())
    write_text(stage / "Run-Protoke.sh", """#!/bin/sh
set -eu
here="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
export PROTOKE_BACKEND="$here/Backend"
exec "$here/App/ProtokeGTK" "$@"
""")
    (stage / "Run-Protoke.sh").chmod(0o755)
    shutil.copy2(ROOT / "release/SWIFT-LICENSE.txt", stage / "SWIFT-LICENSE.txt")
    return "unsigned", run("swift", "--version", capture=True)


def shell_notices(stage, target, signature, tools):
    shutil.copy2(ROOT / "LICENSE", stage / "LICENSE")
    shutil.copy2(ROOT / "release/THIRD-PARTY-NOTICES.md", stage / "THIRD-PARTY-NOTICES.md")
    guide = (ROOT / "release/GETTING-STARTED.md").read_text(encoding="utf-8")
    write_text(stage / "GETTING-STARTED.md", guide.replace("../docs/", "docs/"))
    (stage / "docs").mkdir()
    for document in ("support.md", "project-portability.md", "hardware-qualification.md"):
        shutil.copy2(ROOT / "docs" / document, stage / "docs" / document)
    bundled = [{"type": "library", "name": "Protoke Python render service", "version": version(),
                "licenses": [{"license": {"id": "MIT"}}]}]
    if target.startswith("linux"):
        bundled.append({"type": "library", "name": "Swift runtime and standard library",
                        "version": tools.splitlines()[0],
                        "licenses": [{"license": {"name": "Apache 2.0 with Swift runtime exception"}}]})
    ffmpeg = run(sys.executable, "-c", "import platform_support; print(platform_support.find_ffmpeg() or '')",
                 capture=True)
    build = {"version": version(), "revision": get_revision(), "target": target, "signing": signature,
             "toolchain": tools, "python": platform.python_version(),
             "ffmpeg": run(ffmpeg, "-version", capture=True).splitlines()[0] if ffmpeg else None,
             "externalRuntime": ["Python >=3.10", "FFmpeg with libass and libx264", "FFprobe"]}
    if target.startswith(("windows", "linux")):
        build["externalRuntime"].append("Optional GPU path: system libass, graphics loader and a supported driver")
        lock = tomllib.loads((ROOT / "portable/Cargo.lock").read_text(encoding="utf-8"))
        bundled.extend({"type": "library", "name": item["name"], "version": item["version"]}
                       for item in lock["package"] if "source" in item)
    if target.startswith("windows"):
        build["externalRuntime"].append(".NET 10 Desktop Runtime")
    if target.startswith("linux"):
        build["externalRuntime"].extend(["GTK >=4.4", "GStreamer 1.0 and playback plugins", "libcurl"])
        build["platformLibraries"] = {p: run("pkg-config", "--modversion", p, capture=True)
                                      for p in ("gtk4", "gstreamer-1.0", "libcurl")}
    write_json(stage / "BUILD.json", build)
    write_json(stage / "sbom.cdx.json", {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
                                        "metadata": {"component": {"type": "application", "name": "Protoke",
                                                                     "version": version()}},
                                        "components": bundled})


def build(target, output):
    platform_checks(target)
    output.mkdir(parents=True, exist_ok=True)
    artifact = output / name(target)
    if artifact.exists():
        raise ValueError(f"Output already exists: {artifact}")
    with tempfile.TemporaryDirectory(prefix="protoke-package-") as work:
        stage = Path(work) / "Protoke"
        stage.mkdir()
        signatures = {"macos": macos, "windows": windows, "linux": linux}
        signature, tools = signatures[target.split("-")[0]](stage)
        shell_notices(stage, target, signature, tools)
        with tempfile.TemporaryDirectory(dir=output) as staging:
            draft = Path(staging) / artifact.name
            if target.startswith("macos"):
                run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", stage, draft)
            elif target.startswith("windows"):
                with zipfile.ZipFile(draft, "w", zipfile.ZIP_DEFLATED) as archive:
                    for member in sorted(stage.rglob("*")):
                        if member.is_file():
                            archive.write(member, member.relative_to(stage.parent).as_posix())
            else:
                with tarfile.open(draft, "w:gz") as archive:
                    archive.add(stage, arcname=stage.name)
            verify(draft, target)
            draft.replace(artifact)
    print(artifact)


def archive_entries(members, target):
    entries = set()
    seen = set()
    for entry, directory in members:
        path = PurePosixPath(entry)
        if path.is_absolute() or ".." in path.parts or "\\" in entry or ":" in entry:
            raise ValueError(f"Unsafe archive member: {entry}")
        if path in seen:
            raise ValueError(f"Duplicate archive member: {entry}")
        seen.add(path)
        root = path.parts[:1]
        if root == ("__MACOSX",) and target.startswith("macos"):
            continue
        if root != ("Protoke",) or (not directory and path.suffix.lower() in MEDIA) or any(
                p.startswith(".env") or p in (".git", ".venv", "__pycache__", "models", "cache")
                for p in path.parts):
            raise ValueError(f"Unexpected archive member: {entry}")
        if not directory:
            entries.add(path.as_posix())
    return entries


def verify(artifact, target):
    requirements = set(TARGETS[target]) | COMMON
    if target.startswith("linux"):
        requirements.add("SWIFT-LICENSE.txt")
    if artifact.name != name(target):
        raise ValueError(f"Expected archive {name(target)}, received {artifact.name}.")
    if target.startswith("linux"):
        with tarfile.open(artifact, "r:gz") as archive:
            members = archive.getmembers()
            if any(not (m.isfile() or m.isdir()) for m in members):
                raise ValueError("Unexpected special file in archive.")
            entries = archive_entries(((m.name, m.isdir()) for m in members), target)
            metadata = json.load(archive.extractfile("Protoke/BUILD.json"))
            for entry in ("Run-Protoke.sh", "App/ProtokeGTK"):
                if not archive.getmember("Protoke/" + entry).mode & stat.S_IXUSR:
                    raise ValueError(f"{entry} must be executable.")
    else:
        with zipfile.ZipFile(artifact) as archive:
            members = archive.infolist()
            if any(stat.S_IFMT(m.external_attr >> 16) not in (0, stat.S_IFDIR, stat.S_IFREG) for m in members):
                raise ValueError("Unexpected special file in archive.")
            entries = archive_entries(((m.filename, m.is_dir()) for m in members), target)
            if corrupt := archive.testzip():
                raise ValueError(f"Corrupt archive member: {corrupt}")
            metadata = json.loads(archive.read("Protoke/BUILD.json"))
    if missing := {"Protoke/" + p for p in requirements} - entries:
        raise ValueError(f"Incomplete archive: {sorted(missing)}")
    if metadata["target"] != target or metadata["version"] != version():
        raise ValueError("Build metadata does not match the target or version.")
    return metadata


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def assemble(inputs, output, tag):
    validate_tag(tag)
    output.mkdir(parents=True)
    notes = ["# Protoke " + version(), "", "Portable preview packages. See GETTING-STARTED.md in each archive.",
             "Python and a compatible external FFmpeg installation are required.", "", "## Package signing", ""]
    for target in TARGETS:
        found = list(inputs.glob("*/" + name(target)))
        if len(found) != 1:
            raise ValueError(f"Expected one built archive for {target}, found {len(found)}.")
        metadata = verify(found[0], target)
        if metadata["revision"] != get_revision():
            raise ValueError(f"The build for {target} came from a different source revision.")
        shutil.copy2(found[0], output)
        notes.append(f"- {target} uses {metadata['signing']} signing status.")
    sums = "".join(f"{digest(path)}  {path.name}\n" for path in sorted(output.iterdir()))
    write_text(output / "SHA256SUMS", sums)
    write_text(output / "release-notes.md", "\n".join(notes) + "\n")


def validate_tag(tag):
    if tag != "v" + version():
        raise ValueError(f"Tag {tag!r} must match v{version()} in pyproject.toml.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for action in ("build", "verify"):
        command = commands.add_parser(action)
        command.add_argument("target", choices=TARGETS)
        command.add_argument("path", type=Path)
    command = commands.add_parser("assemble")
    command.add_argument("tag")
    command.add_argument("inputs", type=Path)
    command.add_argument("output", type=Path)
    commands.add_parser("version").add_argument("--tag")
    args = parser.parse_args()
    try:
        if args.action == "build":
            build(args.target, args.path.resolve())
        elif args.action == "verify":
            print(json.dumps(verify(args.path, args.target), indent=2))
        elif args.action == "assemble":
            assemble(args.inputs, args.output, args.tag)
        else:
            if args.tag is not None:
                validate_tag(args.tag)
            print(version())
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Release check failed: {error}\n")


if __name__ == "__main__":
    main()
