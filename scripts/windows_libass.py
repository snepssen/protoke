"""Collect libass and every library it needs from MSYS2 into one folder, for the Windows package.

libass draws the lyrics on the graphics card. An FFmpeg for Windows has it built
in, where no other program can use it, so the package brings its own beside
protoke-render.exe. The licence texts of all parts are collected too.

    pacman -Sy --noconfirm --needed mingw-w64-ucrt-x86_64-libass
    python scripts/windows_libass.py EMPTY_FOLDER [--msys C:\\msys64] [--sources FILE.tar]

Some parts are under the GPL or LGPL. FILE.tar gets their complete source, as
MSYS2 publishes it for exactly these builds. Publish it beside the package.
"""
import argparse
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tarfile
import tempfile
import urllib.request

LIBRARY = "libass-9.dll"
PACKAGE = "mingw-w64-ucrt-x86_64-"
SOURCES = "https://repo.msys2.org/mingw/sources/"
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


#: What MSYS2 calls only "custom". Each text was read; all three allow passing the files on with it.
CUSTOM = {"mingw-w64-bzip2": "bzip2-1.0.6", "mingw-w64-fontconfig": "HPND", "mingw-w64-libpng": "libpng-2.0"}


def described(text):
    """What pacman's record of an installed package says: its name, version, base and licences."""
    fields = {}
    for block in text.strip().split("\n\n"):
        name, *lines = block.splitlines()
        fields[name.strip("%").lower()] = lines
    # MSYS2 marks standard names with a prefix.
    licence = " AND ".join(line.removeprefix("spdx:") for line in fields.get("license", []))
    base = fields.get("base", fields["name"])[0]
    if not licence or licence.startswith("custom"):
        if base not in CUSTOM:
            raise SystemExit(f"Read the licence of {base} and name it in CUSTOM.")
        licence = CUSTOM[base]
    return {"name": fields["name"][0], "version": fields["version"][0], "base": base, "licence": licence}


def source_names(parts):
    """The source archives of every part whose licence asks for them."""
    return sorted({f"{part['base']}-{part['version'].replace(':', '~')}.src.tar.zst" for part in parts.values()
                   if "GPL" in part["licence"] or "MPL" in part["licence"]})


def pack_sources(target, names):
    with tempfile.TemporaryDirectory() as work, tarfile.open(target, "w") as archive:
        for name in names:
            place = Path(work) / name
            with urllib.request.urlopen(SOURCES + name, timeout=60) as answer, place.open("wb") as file:
                shutil.copyfileobj(answer, file)
            archive.add(place, arcname=f"{Path(target).stem}/{name}")
            place.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--msys", type=Path, default=Path("C:/msys64"))
    parser.add_argument("--sources", type=Path, metavar="FILE.tar")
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
    records = [described((folder / "desc").read_text(encoding="utf-8")) for folder in (options.msys / "var/lib/pacman/local").iterdir()
               if folder.name.startswith(PACKAGE)]
    records = {record["name"].removeprefix(PACKAGE): record for record in records}
    parts = {}
    for library in copied.values():
        owner = subprocess.run([options.msys / "usr/bin/pacman.exe", "-Qo", f"/ucrt64/bin/{library.name}"],
                               capture_output=True, text=True, check=True).stdout.split()
        part = owner[-2].removeprefix(PACKAGE)
        parts[part] = {key: records[part][key] for key in ("version", "licence", "base")}
        if parts[part]["version"] != owner[-1] or not parts[part]["licence"]:
            raise SystemExit(f"MSYS2's record of {part} is not clear.")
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
    (options.folder / "libass.json").write_text(json.dumps({"parts": dict(sorted(parts.items())), "sources": source_names(parts), "withoutLicenceText": missing}, indent=1) + "\n",
                                                encoding="utf-8")
    print(f"{len(copied)} libraries from {len(parts)} parts:")
    for part, about in sorted(parts.items()):
        print(f"  {part} {about['version']}: {about['licence']}")
    if missing:
        raise SystemExit("No licence text for: " + ", ".join(missing))
    if options.sources:
        pack_sources(options.sources, source_names(parts))
        print(f"{options.sources.name}: " + ", ".join(source_names(parts)))


if __name__ == "__main__":
    main()
