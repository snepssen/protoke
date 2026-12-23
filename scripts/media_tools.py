"""Collect FFmpeg, FFprobe and libass from Homebrew into a folder that runs without it.

The Mac app finds them in its own bundle when it is built with
PROTOKE_MEDIA_TOOLS naming this folder. Every library outside macOS itself is
copied, pointed at its neighbours and signed again. The licences of all parts
are collected too: FFmpeg with x264 is under the GPL, so an app that contains it
can only be passed on under the GPL's conditions for that part.

    python scripts/media_tools.py EMPTY_FOLDER [--prefix /opt/homebrew]
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

SYSTEM = ("/usr/lib/", "/System/")
LICENCES = ("LICENSE", "LICENCE", "COPYING", "NOTICE", "COPYRIGHT")


def output(*command):
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, check=True).stdout


def libraries(binary):
    """What a program or library loads, as it is written in it."""
    own = output("otool", "-D", binary).splitlines()[1:]
    return [line.split(" (")[0].strip() for line in output("otool", "-L", binary).splitlines()[1:] if line.split(" (")[0].strip() not in own]


def folders(binary):
    lines = output("otool", "-l", binary).splitlines()
    return [lines[i + 2].split("path ", 1)[1].split(" (offset")[0] for i, line in enumerate(lines) if line.strip() == "cmd LC_RPATH"]


def located(name, binary):
    """The file behind a name such as @rpath/libx.dylib."""
    beside = str(binary.parent)
    if not name.startswith("@"):
        return Path(name)
    places = [name.replace("@loader_path", beside)] if name.startswith("@loader_path") else \
        [name.replace("@rpath", folder.replace("@loader_path", beside)) for folder in folders(binary) + [beside]]
    for place in places:
        if Path(place).is_file():
            return Path(place)
    raise SystemExit(f"{binary} needs {name}, which was not found.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--prefix", type=Path, default=Path("/opt/homebrew"))
    options = parser.parse_args()
    target = options.folder.resolve()
    target.mkdir(parents=True, exist_ok=True)
    if any(target.iterdir()):
        raise SystemExit("The folder must be empty.")
    programs, shared = target / "Helpers", target / "Frameworks/Media"
    programs.mkdir()
    shared.mkdir(parents=True)
    full = options.prefix / "opt/ffmpeg-full/bin"
    waiting = [((full / name).resolve(), programs / name) for name in ("ffmpeg", "ffprobe")]
    waiting.append(((options.prefix / "opt/libass/lib/libass.9.dylib").resolve(), shared / "libass.9.dylib"))
    copies = {source: copy for source, copy in waiting}
    while waiting:
        source, copy = waiting.pop()
        shutil.copyfile(source, copy)
        copy.chmod(0o755)
        changes = []
        for name in libraries(source):
            if name.startswith(SYSTEM):
                continue
            found = located(name, source).resolve()
            if found not in copies:
                copies[found] = shared / Path(name).name
                if copies[found] in [c for s, c in copies.items() if s != found]:
                    raise SystemExit(f"Two libraries are called {Path(name).name}.")
                waiting.append((found, copies[found]))
            changes += ["-change", name, f"@loader_path/{os.path.relpath(copies[found], copy.parent)}"]
        if copy.parent == shared:
            changes += ["-id", f"@rpath/{copy.name}"]
        if changes:
            subprocess.run(["install_name_tool", *changes, str(copy)], check=True, stderr=subprocess.DEVNULL)
        subprocess.run(["codesign", "--force", "--sign", "-", str(copy)], check=True, stderr=subprocess.DEVNULL)
    parts, notices = {}, target / "Licenses/Media"
    for source in copies:
        cellar = source.parts.index("Cellar")
        parts[source.parts[cellar + 1]] = (source.parts[cellar + 2], Path(*source.parts[:cellar + 3]))
    missing = []
    for part, (_, root) in sorted(parts.items()):
        texts = [p for p in root.iterdir() if p.is_file() and p.name.upper().startswith(LICENCES)]
        for text in texts:
            (notices / part).mkdir(parents=True, exist_ok=True)
            shutil.copyfile(text, notices / part / text.name)
        if not texts:
            missing.append(part)
    remaining = [f"{copy.name}: {name}" for copy in copies.values() for name in libraries(copy) if not name.startswith((*SYSTEM, "@loader_path"))]
    if remaining:
        raise SystemExit("Still outside the folder:\n" + "\n".join(remaining))
    info = {"parts": {part: version for part, (version, _) in sorted(parts.items())}, "withoutLicenceText": missing,
            "configuration": next(line for line in output(programs / "ffmpeg", "-version").splitlines() if line.startswith("configuration:")).replace(str(options.prefix), "PREFIX")}
    (target / "media-tools.json").write_text(json.dumps(info, indent=1) + "\n")
    print(f"{len(copies)} files from {len(parts)} parts, {sum(c.stat().st_size for c in copies.values()) / 1e6:.0f} MB")
    if missing:
        print("No licence text in: " + ", ".join(missing))


if __name__ == "__main__":
    sys.exit(main())
