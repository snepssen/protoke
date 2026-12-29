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
MEDIA_TOOLS = ("Helpers/ffmpeg", "Helpers/ffprobe", "Helpers/espeak-ng", "Frameworks/Media/libass.9.dylib", "Resources/espeak-ng-data/phontab", "Resources/media-tools.json")
#: What a Mac app runs on besides macOS. It opens without them, so only a check here notices.
MAC_RUNTIME = {
    "macos-arm64": {"PROTOKE_ONNX_LIBRARY": ("Frameworks/libonnxruntime.dylib",), "PROTOKE_MEDIA_TOOLS": MEDIA_TOOLS,
                    "PROTOKE_MLX_SWIFT": ("MacOS/protokehear", "Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib")},
    "macos-x64": {"PROTOKE_ONNX_LIBRARY": ("Frameworks/libonnxruntime.dylib",), "PROTOKE_MEDIA_TOOLS": MEDIA_TOOLS},
}
#: Sources of the GPL programs inside the Mac app, published beside it.
MEDIA_SOURCE = "Protoke-{}-media-tools-source.tar"
#: The same for the libraries beside the Windows renderer, from scripts/windows_libass.py.
WINDOWS_SOURCE = "Protoke-{}-windows-libass-source.tar"
MAC_TOOLS = ("ProtokeMac", "protoke", "protokealign", "protokerender")
ONNX_RUNTIME = "1.24.2"
TARGETS = {
    "macos-arm64": ("Protoke.app/Contents/MacOS/ProtokeMac", "Protoke.app/Contents/Resources/build-info.json"),
    "macos-x64": ("Protoke.app/Contents/MacOS/ProtokeMac", "Protoke.app/Contents/Resources/build-info.json"),
    "windows-x64": ("App/Protoke.Windows.exe", "App/protoke.exe", "App/protokealign.exe", "App/protoke-render.exe", "App/swiftCore.dll", "App/Foundation.dll", "App/libass-9.dll", "Licenses/libass/libass.json",
                    "App/build-info.json", "lib/onnxruntime.dll", "Licenses/onnxruntime/LICENSE", "Licenses/onnxruntime/ThirdPartyNotices.txt",
                    "Licenses/dotnet/LICENSE.txt", "Licenses/dotnet/ThirdPartyNotices.txt", "SWIFT-LICENSE.txt", "Run-Protoke.cmd"),
    **{target: ("App/ProtokeGTK", "App/protoke", "App/protokealign", "App/protoke-render", "App/build-info.json", "lib/libonnxruntime.so",
                "Licenses/onnxruntime/LICENSE", "Licenses/onnxruntime/ThirdPartyNotices.txt", "Run-Protoke.sh") for target in ("linux-x64", "linux-arm64")},
}
#: What a release needs. Linux on ARM builds too, and is not published until it has a runner.
PUBLISHED = tuple(target for target in TARGETS if target != "linux-arm64")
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


def require_runtime(contents, target):
    """Stop a release that lacks a tool or a native inference library."""
    missing = [f"MacOS/{tool}" for tool in MAC_TOOLS if not os.access(contents / "MacOS" / tool, os.X_OK)]
    for setting, files in MAC_RUNTIME[target].items():
        if absent := [name for name in files if not (contents / name).is_file()]:
            missing.append(f"{' and '.join(absent)} (set {setting})")
    if missing:
        raise ValueError("This build is not complete enough to release. Missing: " + "; ".join(missing) + ".")
    # The bundled library, not the one named for the build.
    clean = {key: value for key, value in os.environ.items() if key != "PROTOKE_ONNX_LIBRARY"}
    found = json.loads(run(contents / "MacOS/protoke", "runtime", capture=True, env=clean))
    if found.get("version") != ONNX_RUNTIME:
        raise ValueError(f"The app needs ONNX Runtime {ONNX_RUNTIME} and found {found.get('version') or 'none that opens'}.")
    run(contents / "Helpers/ffmpeg", "-version", capture=True, env=clean)
    run(contents / "Helpers/espeak-ng", "-q", "--ipa", "-v", "en-us", "ready", capture=True, env={**clean, "ESPEAK_DATA_PATH": str(contents / "Resources/espeak-ng-data")})


def require_system(contents):
    """Every program and library must run on the oldest macOS that the app says it runs on."""
    promised = run("plutil", "-extract", "LSMinimumSystemVersion", "raw", contents / "Info.plist", capture=True)

    def number(text):
        return tuple(map(int, text.split(".")))
    late = []
    for code in (*contents.glob("MacOS/*"), *contents.glob("Helpers/*"), *contents.glob("Frameworks/**/*.dylib")):
        asked = re.findall(r"^\s*(?:minos|version) (\d+(?:\.\d+)+)$", re.split(r"LC_BUILD_VERSION|LC_VERSION_MIN_MACOSX", run("otool", "-l", code, capture=True), maxsplit=1)[-1], re.M)
        if not asked or number(asked[0]) > number(promised):
            late.append(f"{code.name} ({asked[0] if asked else 'unknown'})")
    if late:
        raise ValueError(f"The app promises macOS {promised}. These need a later one: " + ", ".join(sorted(late)) + ".")


def acoustic_pilot(app, signature):
    """What this release may say about the acoustic pilot. See scripts/pilot_release.py.

    An ad-hoc release keeps the qualified helper as it is, so its seal holds.
    Any other signature changes the helper, which is then qualified again. A
    helper that is not qualified is not shipped."""
    import pilot_release

    helper, qualified = app / "Contents/MacOS/protokepilot", os.getenv("PROTOKE_QUALIFIED_PILOT")
    if not helper.exists():
        return {"status": "not included"}
    if signature == "ad-hoc":
        if digest(helper) != pilot_release.QUALIFIED_HELPER:
            raise ValueError("The acoustic helper in this app is not the qualified one.")
        return {"status": "qualified", "helperSHA256": digest(helper), "programSHA256": pilot_release.program_digest(helper)}
    # Its reports and models hold private recordings and weights: never beside the archive that is published.
    work = os.getenv("PROTOKE_PILOT_QUALIFICATION")
    if not work:
        raise ValueError("Set PROTOKE_PILOT_QUALIFICATION to an empty private folder for the qualification of the signed helper.")
    return pilot_release.qualify(app, Path(qualified), Path(work) / "work", Path(work) / "models")


def macos(stage, target):
    identity = os.getenv("PROTOKE_CODESIGN_IDENTITY", "-")
    profile = os.getenv("PROTOKE_NOTARY_PROFILE")
    if profile and identity == "-":
        raise ValueError("Notarization requires a Developer ID signing identity.")
    run("bash", "macos/build.sh")
    app = stage / "Protoke.app"
    run("ditto", ROOT / "macos/dist/Protoke.app", app)
    plist = app / "Contents/Info.plist"
    run("plutil", "-insert", "CFBundleShortVersionString", "-string", version(), plist)
    run("plutil", "-insert", "CFBundleVersion", "-string", version(), plist)
    opts = ["--options", "runtime", "--timestamp"] if identity != "-" else []
    # Inside out. The hardened runtime refuses a library that another identity signed.
    contents = app / "Contents"
    require_runtime(contents, target)
    pilot = contents / "MacOS/protokepilot"
    if not os.getenv("PROTOKE_QUALIFIED_PILOT"):
        # The app then says that this build has no acoustic pilot.
        print("No qualified acoustic helper was given (PROTOKE_QUALIFIED_PILOT), so this release leaves the pilot out.")
        pilot.unlink()
    for code in (*sorted(contents.glob("Frameworks/**/*.dylib")), *sorted(contents.glob("Helpers/*")), *sorted(contents.glob("Resources/*.bundle")),
                 *sorted((contents / "MacOS").iterdir())):
        if code == pilot and identity == "-":
            continue                # its own ad-hoc signature is part of what was qualified
        run("codesign", "--force", "--sign", identity, *opts, code)
    run("codesign", "--force", "--sign", identity, *opts, app)
    run("codesign", "--verify", "--deep", "--strict", app)
    require_runtime(contents, target)          # the signed library must still open
    require_system(contents)
    signature = "ad-hoc" if identity == "-" else "developer-id"
    qualification = acoustic_pilot(app, signature)
    if profile:
        with tempfile.TemporaryDirectory() as work:
            submission = Path(work) / "notarization.zip"
            run("ditto", "-c", "-k", "--keepParent", app, submission)
            keychain = os.getenv("PROTOKE_NOTARY_KEYCHAIN")
            run("xcrun", "notarytool", "submit", submission, "--keychain-profile", profile, *(("--keychain", keychain) if keychain else ()), "--wait")
        run("xcrun", "stapler", "staple", app)
        run("xcrun", "stapler", "validate", app)
        signature = "developer-id-notarized"
    return signature, run("swift", "--version", capture=True), {"acousticPilot": qualification}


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


CRATE_PLATFORMS = {"windows-x64": "x86_64-pc-windows-msvc", "linux-x64": "x86_64-unknown-linux-gnu", "linux-arm64": "aarch64-unknown-linux-gnu"}
LICENCE_FILE = re.compile(r"(?:licen[cs]e|copying|unlicense|notice)", re.IGNORECASE)


def crate_notices(stage, target):
    """The licence texts of every crate inside the portable renderer, and its entries for the inventory."""
    found = json.loads(run("cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", CRATE_PLATFORMS[target],
                           "--manifest-path", ROOT / "portable/Cargo.toml", capture=True))
    needs = {node["id"]: [dep["pkg"] for dep in node["deps"] if any(kind["kind"] is None for kind in dep["dep_kinds"])]
             for node in found["resolve"]["nodes"]}
    waiting, used = [found["resolve"]["root"]], set()
    while waiting:
        if (crate := waiting.pop()) not in used:
            used.add(crate)
            waiting.extend(needs[crate])
    crates = sorted((crate for crate in found["packages"] if crate["id"] in used and crate["source"]), key=lambda crate: (crate["name"], crate["version"]))
    texts = {crate["id"]: sorted(file for file in Path(crate["manifest_path"]).parent.iterdir() if file.is_file() and LICENCE_FILE.match(file.name))
             for crate in crates}
    # The Apache licence is the same text everywhere, so it can stand in for a crate that names it without including it.
    apache = next(file for files in texts.values() for file in files if "apache" in file.name.lower())
    place, listed = stage / "Licenses/rust", []
    for crate in crates:
        label, licence = f"{crate['name']}-{crate['version']}", crate["license"]
        files = texts[crate["id"]]
        if not files and "Apache-2.0" in (licence or ""):
            files = [apache]
        if not licence or not files and "CC0-1.0" not in licence:
            raise ValueError(f"The licence of the crate {label} is not clear. Check it before releasing.")
        for file in files:
            (place / label).mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, place / label / file.name)
        listed.append({"type": "library", "name": crate["name"], "version": crate["version"], "licenses": [{"expression": licence.replace("/", " OR ")}]})
    return listed


def dotnet_notices(stage):
    """Microsoft's own notices for the runtime inside the package."""
    sdks = run("dotnet", "--list-sdks", capture=True).splitlines()
    home = Path(re.fullmatch(r"\S+ \[(.+)\]", sdks[-1].strip())[1]).parent
    place = stage / "Licenses/dotnet"
    place.mkdir(parents=True)
    for notice in ("LICENSE.txt", "ThirdPartyNotices.txt"):
        shutil.copyfile(home / notice, place / notice)


def swift_runtime():
    """The folder with Swift's own libraries, which its installer puts on PATH."""
    for folder in os.environ["PATH"].split(os.pathsep):
        if folder and (Path(folder) / "swiftCore.dll").is_file():
            return Path(folder)
    raise ValueError("Swift's runtime libraries are not on PATH.")


def windows(stage, target):
    app = stage / "App"
    run("dotnet", "publish", ROOT / "windows/Protoke.Windows/Protoke.Windows.csproj",
        "-c", "Release", "-r", "win-x64", "--self-contained", "true", "-p:Version=" + version(), "-o", app)
    opts = ["swift", "build", "--package-path", ROOT / "macos", "-c", "release"]
    for program in ("protoke", "protokealign"):                       # the window looks for the tools beside itself
        run(*opts, "--product", program)
    built = Path(run(*opts, "--show-bin-path", capture=True))
    for program in ("protoke.exe", "protokealign.exe"):
        shutil.copy2(built / program, app / program)
    for part in sorted(swift_runtime().glob("*.dll")):
        if not (app / part.name).exists():
            shutil.copy2(part, app / part.name)
    bundle_portable_renderer(stage)
    bundle_libass(stage)
    bundle_onnx(stage, stage / "lib/onnxruntime.dll", app / "protoke.exe")
    dotnet_notices(stage)
    write_json(app / "build-info.json", {"version": version(), "commit": get_revision(), "variant": target})
    write_text(stage / "Run-Protoke.cmd", '@echo off\nstart "" "%~dp0App\\Protoke.Windows.exe" %*\n')
    shutil.copy2(ROOT / "release/SWIFT-LICENSE.txt", stage / "SWIFT-LICENSE.txt")
    thumbprint = os.getenv("PROTOKE_AUTHENTICODE_THUMBPRINT")
    if thumbprint:
        own = [app / name for name in ("Protoke.Windows.exe", "protoke.exe", "protokealign.exe", "protoke-render.exe")]
        run("signtool", "sign", "/sha1", thumbprint, "/fd", "SHA256", "/tr",
            "http://timestamp.digicert.com", "/td", "SHA256", *own)
        run("signtool", "verify", "/pa", *own)
    tools = run("swift", "--version", capture=True) + "\n.NET " + run("dotnet", "--version", capture=True)
    return "authenticode" if thumbprint else "unsigned", tools, {}


def bundle_libass(stage):
    """What draws the lyrics on the graphics card, from scripts/windows_libass.py. Windows itself has none."""
    folder = os.getenv("PROTOKE_LIBASS_FOLDER")
    if not folder or not (Path(folder) / "libass-9.dll").is_file():
        raise ValueError("Set PROTOKE_LIBASS_FOLDER to the folder that scripts/windows_libass.py filled.")
    for part in sorted(Path(folder).glob("*.dll")):
        if (stage / "App" / part.name).exists():
            raise ValueError(f"Two libraries are called {part.name}.")
        shutil.copyfile(part, stage / "App" / part.name)
    shutil.copytree(Path(folder) / "Licenses", stage / "Licenses/libass")
    shutil.copyfile(Path(folder) / "libass.json", stage / "Licenses/libass/libass.json")


def bundle_onnx(stage, place, tool):
    """The inference library and its notices, from scripts/fetch_runtime.py. The bundled tool must open it."""
    named = os.getenv("PROTOKE_ONNX_LIBRARY")
    if not named or not Path(named).is_file():
        raise ValueError("Set PROTOKE_ONNX_LIBRARY to the library that scripts/fetch_runtime.py prints.")
    place.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(named, place)
    place.chmod(0o755)
    licences = stage / "Licenses/onnxruntime"
    licences.mkdir(parents=True)
    for notice in ("LICENSE", "ThirdPartyNotices.txt"):
        shutil.copyfile(Path(named).with_name(notice), licences / notice)
    clean = {key: value for key, value in os.environ.items() if key != "PROTOKE_ONNX_LIBRARY"}
    found = json.loads(run(tool, "runtime", capture=True, env=clean))
    if found.get("version") != ONNX_RUNTIME:
        raise ValueError(f"This package needs ONNX Runtime {ONNX_RUNTIME} and found {found.get('version') or 'none that opens'}.")


def linux(stage, target):
    for query in (("--atleast-version=4.4", "gtk4"), ("--exists", "gstreamer-1.0", "libcurl")):
        run("pkg-config", *query)
    opts = ["swift", "build", "--package-path", ROOT / "linux", "-c", "release", "--static-swift-stdlib"]
    built = Path(run(*opts, "--show-bin-path", capture=True))
    (stage / "App").mkdir()
    for program in ("protoke", "protokealign", "ProtokeGTK"):          # the window looks for the tools beside itself
        run(*opts, "--product", program)
        shared = run("ldd", built / program, capture=True)
        if "libswift" in shared or "not found" in shared:
            raise ValueError(f"{program} has a shared Swift runtime or a missing library:\n{shared}")
        shutil.copy2(built / program, stage / "App" / program)
    bundle_portable_renderer(stage)
    bundle_onnx(stage, stage / "lib/libonnxruntime.so", stage / "App/protoke")
    write_json(stage / "App/build-info.json", {"version": version(), "commit": get_revision(), "variant": target})
    write_text(stage / "Run-Protoke.sh", """#!/bin/sh
set -eu
here="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
exec "$here/App/ProtokeGTK" "$@"
""")
    (stage / "Run-Protoke.sh").chmod(0o755)
    shutil.copy2(ROOT / "release/SWIFT-LICENSE.txt", stage / "SWIFT-LICENSE.txt")
    return "unsigned", run("swift", "--version", capture=True), {}


def library(name, licence, release=None):
    return {"type": "library", "name": name, **({"version": release} if release else {}),
            "licenses": [{"license": {"id": licence}}]}


def shell_notices(stage, target, signature, tools, facts):
    shutil.copy2(ROOT / "LICENSE", stage / "LICENSE")
    shutil.copy2(ROOT / "release/THIRD-PARTY-NOTICES.md", stage / "THIRD-PARTY-NOTICES.md")
    guide = (ROOT / "release/GETTING-STARTED.md").read_text(encoding="utf-8")
    write_text(stage / "GETTING-STARTED.md", guide.replace("../docs/", "docs/"))
    (stage / "docs").mkdir()
    for document in ("support.md", "project-portability.md", "hardware-qualification.md"):
        shutil.copy2(ROOT / "docs" / document, stage / "docs" / document)
    mac = target.startswith("macos")
    bundled = [library("acoustic-core", "MIT", "0.3.2")]
    if target.startswith("windows"):
        bundled.append(library(".NET Desktop Runtime", "MIT", tools.rsplit(" ", 1)[-1]))
    if not mac:
        bundled.append({"type": "library", "name": "Swift runtime and standard library",
                        "version": tools.splitlines()[0],
                        "licenses": [{"license": {"name": "Apache 2.0 with Swift runtime exception"}}]})
    contents = stage / "Protoke.app/Contents"
    if (contents / "Frameworks/libonnxruntime.dylib").is_file() or (stage / "Licenses/onnxruntime").is_dir():
        bundled.append(library("ONNX Runtime", "MIT", ONNX_RUNTIME))
    if (tools_inside := contents / "Resources/media-tools.json").is_file():
        # FFmpeg with x264 and eSpeak NG are GPL software: their source is published beside this archive.
        bundled.extend({"type": "library", "name": part, "version": about["version"], "licenses": [{"license": {"name": about["licence"]}}],
                        "externalReferences": [{"type": "source-distribution", "url": about["source"]}]}
                       for part, about in json.loads(tools_inside.read_text())["parts"].items())
    if (drawing := stage / "Licenses/libass/libass.json").is_file():
        bundled.extend({"type": "library", "name": part, "version": about["version"], "licenses": [{"license": {"name": about["licence"]}}]}
                       for part, about in json.loads(drawing.read_text(encoding="utf-8"))["parts"].items())
    if (contents / "MacOS/protokehear").is_file():
        bundled.extend([library("MLX Swift", "MIT", "0.32.3"), library("MLX", "MIT"), library("MLX C", "MIT"),
                        library("fmt", "MIT"), library("JSON for Modern C++", "MIT"), library("metal-cpp", "Apache-2.0"),
                        library("Swift Numerics", "Apache-2.0"), library("parakeet-mlx (ported)", "Apache-2.0", "0.8.1")])
    ffmpeg = run(sys.executable, "-c", "import platform_support; print(platform_support.find_ffmpeg() or '')",
                 capture=True)
    build = {"version": version(), "revision": get_revision(), "target": target, "signing": signature,
             "toolchain": tools, "python": platform.python_version(),
             "ffmpeg": run(ffmpeg, "-version", capture=True).splitlines()[0] if ffmpeg else None,
             "externalRuntime": ["FFmpeg with libass and libx264", "FFprobe",
                                 *(("libass",) if mac else ()), "eSpeak NG (optional: sounds inside words)"], **facts}
    if (contents / "Resources/media-tools.json").is_file():
        build["externalRuntime"] = []
    if target.startswith(("windows", "linux")):
        build["externalRuntime"].append("GPU path: a graphics driver" if target.startswith("windows") else
                                        "GPU path: system libass, graphics loader and a supported driver")
        bundled.extend(crate_notices(stage, target))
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
        signature, tools, facts = signatures[target.split("-")[0]](stage, target)
        shell_notices(stage, target, signature, tools, facts)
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
            for entry in ("Run-Protoke.sh", "App/ProtokeGTK", "App/protoke", "App/protokealign", "App/protoke-render"):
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
            if target.startswith("macos"):
                verify_mac(archive, entries, metadata, target)
    if private := sorted(entry for entry in entries if "pilot" in PurePosixPath(entry).name.lower() and not target.startswith("macos")):
        raise ValueError(f"The experimental pilot is not for release: {private}")
    if unpublished := sorted(entry for entry in entries if "/WordSounds/" in entry):
        raise ValueError(f"The sound timing model is installed from Settings and is never part of a package: {unpublished}")
    if not target.startswith("macos") and not any(entry.startswith("Protoke/Licenses/rust/") for entry in entries):
        raise ValueError("The archive lacks the licences of the portable renderer's crates.")
    if python := sorted(entry for entry in entries if entry.endswith(".py")):
        raise ValueError(f"This package must not contain Python: {python[:3]}")
    if missing := {"Protoke/" + p for p in requirements} - entries:
        raise ValueError(f"Incomplete archive: {sorted(missing)}")
    if metadata["target"] != target or metadata["version"] != version():
        raise ValueError("Build metadata does not match the target or version.")
    return metadata


def verify_mac(archive, entries, metadata, target):
    contents = "Protoke/Protoke.app/Contents/"
    needed = [name for files in MAC_RUNTIME[target].values() for name in files]
    if missing := {contents + name for name in needed} - entries:
        raise ValueError(f"The archive lacks native inference libraries: {sorted(missing)}")
    pilot, helper = metadata.get("acousticPilot") or {}, contents + "MacOS/protokepilot"
    if (pilot.get("status") == "qualified") != (helper in entries):
        raise ValueError("The archive and its build record disagree about the acoustic pilot.")
    if helper in entries and hashlib.sha256(archive.read(helper)).hexdigest() != pilot["helperSHA256"]:
        raise ValueError("The acoustic helper in the archive is not the one that was qualified.")


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def assemble(inputs, output, tag, media_source):
    validate_tag(tag)
    if media_source.name != MEDIA_SOURCE.format(version()) or not media_source.is_file():
        raise ValueError(f"The Mac apps carry GPL programs. Make {MEDIA_SOURCE.format(version())} with scripts/media_tools.py sources.")
    windows_source = list(inputs.glob("*/" + WINDOWS_SOURCE.format(version())))
    if len(windows_source) != 1:
        raise ValueError(f"The Windows ZIP carries LGPL libraries. The Windows build must also give {WINDOWS_SOURCE.format(version())}.")
    output.mkdir(parents=True)
    for source in (media_source, *windows_source):
        shutil.copyfile(source, output / source.name)
    notes = ["# Protoke " + version(), "", "Portable preview packages. See GETTING-STARTED.md in each archive.",
             "The Mac apps carry FFmpeg, libass and eSpeak NG. On Windows and Linux, FFmpeg with libass is installed separately. No package uses Python.",
             "", "Windows and Linux are previews: they were built and tested on virtual machines, not yet on real computers with a graphics card.",
             "", f"FFmpeg with x264 and eSpeak NG are under the GPL. `{media_source.name}` holds their complete source and the script that builds them.",
             f"The Windows ZIP carries libass and libraries under the LGPL and GPL. `{windows_source[0].name}` holds their source as MSYS2 publishes it.", "", "## Package signing", ""]
    for target in PUBLISHED:
        found = list(inputs.glob("*/" + name(target)))
        if len(found) != 1:
            raise ValueError(f"Expected one built archive for {target}, found {len(found)}.")
        metadata = verify(found[0], target)
        if metadata["revision"] != get_revision():
            raise ValueError(f"The build for {target} came from a different source revision.")
        shutil.copy2(found[0], output)
        notes.append(f"- {target} uses {metadata['signing']} signing status.")
        if pilot := metadata.get("acousticPilot"):
            notes.append(f"  - Experimental acoustic pilot: {pilot['status']}.")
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
    command.add_argument("media_source", type=Path)
    commands.add_parser("version").add_argument("--tag")
    args = parser.parse_args()
    try:
        if args.action == "build":
            build(args.target, args.path.resolve())
        elif args.action == "verify":
            print(json.dumps(verify(args.path, args.target), indent=2))
        elif args.action == "assemble":
            assemble(args.inputs, args.output, args.tag, args.media_source)
        else:
            if args.tag is not None:
                validate_tag(args.tag)
            print(version())
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Release check failed: {error}\n")


if __name__ == "__main__":
    main()
