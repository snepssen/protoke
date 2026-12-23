"""Collect libass and every library it needs from MSYS2 into one folder, for the Windows package.

libass draws the lyrics on the graphics card. An FFmpeg for Windows has it built
in, where no other program can use it, so the package brings its own beside
protoke-render.exe. The licence texts of all parts are collected too.

    pacman -Sy --noconfirm --needed mingw-w64-ucrt-x86_64-libass
    python scripts/windows_libass.py EMPTY_FOLDER [--msys C:\\msys64]
"""
import argparse
import json
from pathlib import Path
import shutil
import struct
import subprocess

LIBRARY = "libass-9.dll"
PACKAGE = "mingw-w64-ucrt-x86_64-"
#: What a package leaves out: MSYS2's libass has no licence file.
OWN = {"libass": Path(__file__).resolve().parents[1] / "release/LIBASS-LICENSE.txt"}


def imports(path):
    """The names of the libraries a Windows program or library loads."""
    data = Path(path).read_bytes()
    header = struct.unpack_from("<I", data, 0x3C)[0]
    if data[:2] != b"MZ" or data[header:header + 4] != b"PE\0\0":
        raise ValueError(f"{path} is not a Windows library.")
    count, optional = struct.unpack_from("<H", data, header + 6)[0], struct.unpack_from("<H", data, header + 20)[0]
    start = header + 24
    tables = start + (112 if struct.unpack_from("<H", data, start)[0] == 0x20B else 96)
    parts = [struct.unpack_from("<4I", data, start + optional + 40 * i + 8) for i in range(count)]

    def place(address):
        for size, virtual, length, raw in parts:
            if virtual <= address < virtual + max(size, length):
                return address - virtual + raw
        raise ValueError(f"{path} is damaged.")

    found = []
    # The ordinary and the delayed table: where the name's address is, and how long an entry is.
    for table, name, length in ((1, 12, 20), (13, 4, 32)):
        address = struct.unpack_from("<I", data, tables + 8 * table)[0]
        entry = place(address) if address else None
        while entry is not None and (named := struct.unpack_from("<I", data, entry + name)[0]):
            text = place(named)
            found.append(data[text:data.index(b"\0", text)].decode("ascii"))
            entry += length
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--msys", type=Path, default=Path("C:/msys64"))
    options = parser.parse_args()
    programs, licences = options.msys / "ucrt64/bin", options.msys / "ucrt64/share/licenses"
    options.folder.mkdir(parents=True, exist_ok=True)
    if any(options.folder.iterdir()):
        raise SystemExit("The folder must be empty.")
    here, waiting, copied = {p.name.lower(): p for p in programs.glob("*.dll")}, [LIBRARY], {}
    while waiting:
        name = waiting.pop().lower()
        if name in copied or (name not in here and name != LIBRARY):      # the rest belongs to Windows
            continue
        copied[name] = here[name]
        shutil.copyfile(here[name], options.folder / here[name].name)
        waiting += imports(here[name])
    parts = {}
    for library in copied.values():
        owner = subprocess.run([options.msys / "usr/bin/pacman.exe", "-Qo", f"/ucrt64/bin/{library.name}"],
                               capture_output=True, text=True, check=True).stdout.split()
        parts[owner[-2].removeprefix(PACKAGE)] = owner[-1]
    missing = []
    for part in sorted(parts):
        texts = [p for p in (licences / part).rglob("*") if p.is_file()] if (licences / part).is_dir() else []
        for text in texts:
            target = options.folder / "Licenses" / part / text.relative_to(licences / part)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(text, target)
        if not texts and part in OWN:
            (options.folder / "Licenses" / part).mkdir(parents=True)
            shutil.copyfile(OWN[part], options.folder / "Licenses" / part / "COPYING")
        elif not texts:
            missing.append(part)
    (options.folder / "libass.json").write_text(json.dumps({"parts": dict(sorted(parts.items())), "withoutLicenceText": missing}, indent=1) + "\n",
                                                encoding="utf-8")
    print(f"{len(copied)} libraries from {len(parts)} parts: " + ", ".join(f"{part} {number}" for part, number in sorted(parts.items())))
    if missing:
        raise SystemExit("No licence text for: " + ", ".join(missing))


if __name__ == "__main__":
    main()
