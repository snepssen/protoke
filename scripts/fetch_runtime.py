"""Fetch the ONNX Runtime a release bundles: the official build, pinned by its checksum.

    python scripts/fetch_runtime.py linux-x64 FOLDER

Prints the library's path, for PROTOKE_ONNX_LIBRARY. Its licence and notices are put beside it.
An archive already in FOLDER is used again when its checksum is right.
"""
import hashlib
from pathlib import Path
import sys
import tarfile
import urllib.request
import zipfile

VERSION = "1.24.2"
BUILDS = {
    "linux-x64": ("onnxruntime-linux-x64-1.24.2.tgz", "43725474ba5663642e17684717946693850e2005efbd724ac72da278fead25e6", "lib/libonnxruntime.so.1.24.2", "libonnxruntime.so"),
    "linux-arm64": ("onnxruntime-linux-aarch64-1.24.2.tgz", "6715b3d19965a2a6981e78ed4ba24f17a8c30d2d26420dbed10aac7ceca0085e", "lib/libonnxruntime.so.1.24.2", "libonnxruntime.so"),
    "windows-x64": ("onnxruntime-win-x64-1.24.2.zip", "8e3e9c826375352e29cb2614fe44f3d7a4b0ff7b8028ad7a456af9d949a7e8b0", "lib/onnxruntime.dll", "onnxruntime.dll"),
}
NOTICES = ("LICENSE", "ThirdPartyNotices.txt")


def fetch(target, folder):
    archive, checksum, library, name = BUILDS[target]
    folder.mkdir(parents=True, exist_ok=True)
    source = folder / archive
    if not source.is_file() or hashlib.sha256(source.read_bytes()).hexdigest() != checksum:
        with urllib.request.urlopen(f"https://github.com/microsoft/onnxruntime/releases/download/v{VERSION}/{archive}", timeout=120) as answer:
            data = answer.read()
        if hashlib.sha256(data).hexdigest() != checksum:
            raise SystemExit(f"{archive} does not have the pinned checksum.")
        source.write_bytes(data)
    root = archive.removesuffix(".tgz").removesuffix(".zip")
    # Only these files, by name: nothing else in the archive is written.
    for member, place in ((library, name), *((notice, notice) for notice in NOTICES)):
        if archive.endswith(".zip"):
            with zipfile.ZipFile(source) as held:
                data = held.read(f"{root}/{member}")
        else:
            with tarfile.open(source) as held:
                data = held.extractfile(f"{root}/{member}").read()
        (folder / place).write_bytes(data)
    (folder / name).chmod(0o755)
    return folder / name


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in BUILDS:
        raise SystemExit(__doc__)
    print(fetch(sys.argv[1], Path(sys.argv[2]).resolve()))
