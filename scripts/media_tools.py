"""Build the media tools of the Mac app from source: FFmpeg, FFprobe, libass and eSpeak NG.

    python scripts/media_tools.py build EMPTY_FOLDER --sources FOLDER [--arch arm64|x86_64] [--work FOLDER] [--download]
    python scripts/media_tools.py sources FILE.tar --sources FOLDER

The app finds them in its own bundle when it is built with PROTOKE_MEDIA_TOOLS naming the first
folder. They run on the same macOS as the app (14.0), load nothing outside macOS and themselves,
and hold no path of the computer that built them. Each is checked before the folder is finished.

FFmpeg with x264 is under the GPL, version 2 or later, and eSpeak NG under the GPL, version 3 or
later. Whoever passes the app on must offer their source: `sources` writes everything that is
needed into one archive, to be published beside the app. --download fetches missing sources from
the addresses below; every archive must have the checksum below either way.

An Intel build needs nasm. CMake is needed for both.
"""
import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

MINIMUM = "14.0"
SYSTEM = ("/usr/lib/", "/System/Library/")
X264 = "b35605ace3ddf7c1a5d67a2eb553f034aef41d55"
#: name: version, licence, address, SHA-256, licence texts
SOURCES = {
    "ffmpeg": ("9.0.1", "GPL-2.0-or-later", "https://ffmpeg.org/releases/ffmpeg-9.0.1.tar.xz",
               "cf38e0e28c7e5605942c4a77755349b0145804a397af37eb1fb4c77cb237f635", ("LICENSE.md", "COPYING.GPLv2", "COPYING.LGPLv2.1")),
    "x264": ("b35605ac", "GPL-2.0-or-later", "https://code.videolan.org/videolan/x264.git", None, ("COPYING",)),
    "libass": ("0.17.5", "ISC", "https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz",
               "2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc", ("COPYING",)),
    "freetype": ("2.15.0", "FTL", "https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz",
                 "93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5", ("LICENSE.TXT", "docs/FTL.TXT")),
    "fribidi": ("1.0.17", "LGPL-2.1-or-later", "https://github.com/fribidi/fribidi/releases/download/v1.0.17/fribidi-1.0.17.tar.xz",
                "6949dcde27d41cebad1fd741fcafc36d55a1020d2d872d4a6eb3914caabbada2", ("COPYING",)),
    "harfbuzz": ("15.2.0", "MIT-Modern-Variant", "https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz",
                 "e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb", ("COPYING",)),
    "espeak-ng": ("1.52.0", "GPL-3.0-or-later", "https://github.com/espeak-ng/espeak-ng/archive/refs/tags/1.52.0.tar.gz",
                  "bb4338102ff3b49a81423da8a1a158b420124b055b60fa76cfb4b18677130a23", ("COPYING", "COPYING.APACHE", "COPYING.BSD2", "COPYING.UCD")),
}


def archive(name):
    version, _, address, *_ = SOURCES[name]
    return f"{name}-{version}" + (".tar" if name == "x264" else ".tar.gz" if address.endswith(".gz") else ".tar.xz")


def contents_digest(path):
    """What is in a tar archive, whatever wrote it: git's own archives differ between its versions."""
    whole = hashlib.sha256()
    with tarfile.open(path) as tar:
        for item in sorted(tar.getmembers(), key=lambda item: item.name):
            data = tar.extractfile(item).read() if item.isfile() else item.linkname.encode()
            whole.update(f"{item.name}\0{item.mode & 0o111}\0{len(data)}\0".encode() + data)
    return whole.hexdigest()


X264_CONTENTS = "bf8fb489248b56c37c5a4663e784ecdf5b0465d10a6f2d3d85745aadfa248d99"


def fetch_x264(target):
    with tempfile.TemporaryDirectory() as work:
        git = ("git", "-C", work)
        subprocess.run([*git, "init", "-q"], check=True)
        subprocess.run([*git, "fetch", "-q", "--depth", "1", SOURCES["x264"][2], X264], check=True)
        subprocess.run([*git, "archive", "--format=tar", f"--prefix=x264-{X264[:8]}/", "-o", str(target.resolve()), X264], check=True)


def checked(folder, download=False):
    """The source archives, each with the content that is pinned here."""
    found = {}
    for name, (_, _, address, digest, _) in SOURCES.items():
        path = folder / archive(name)
        if not path.is_file():
            if not download:
                raise SystemExit(f"{path.name} is missing. Get it from {address}, or use --download.")
            folder.mkdir(parents=True, exist_ok=True)
            if name == "x264":
                fetch_x264(path)
            else:
                subprocess.run(["curl", "-fsSL", "--proto", "=https", "--retry", "3", "-o", str(path), address], check=True)
        actual = contents_digest(path) if name == "x264" else hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != (digest or X264_CONTENTS):
            raise SystemExit(f"{path.name} is not the pinned source.")
        found[name] = path
    return found


def output(*command):
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, check=True).stdout


class Build:
    def __init__(self, sources, work, arch):
        self.work, self.arch, self.prefix = work, arch, work / "made"
        self.host = {"arm64": "aarch64", "x86_64": "x86_64"}[arch] + "-apple-darwin"
        self.cross = arch != platform.machine()
        self.source = {}
        for name, path in sources.items():
            with tarfile.open(path) as tar:
                tar.extractall(work, filter="data")
            self.source[name] = work / f"{name}-{SOURCES[name][0]}"
        self.flags = f"-arch {arch} -mmacosx-version-min={MINIMUM} -O2 -Werror=partial-availability -ffile-prefix-map={work}=."
        (work / "bin").mkdir()
        # macOS has no pkg-config. FFmpeg asks it about two libraries, and one script only whether it exists.
        ask = work / "bin/pkg-config"
        ask.write_text(f"""#!/bin/sh
for last; do :; done
case "$1 $last" in
    --version*) echo 2.0.0 ;;
    --atleast-pkgconfig-version*) ;;
    *--exists*libass*|*--exists*x264*) ;;
    *--cflags*libass*|*--cflags*x264*) echo "-I{self.prefix}/include" ;;
    *--libs*libass*) echo "-L{self.prefix}/lib -lass" ;;
    *--libs*x264*) echo "-L{self.prefix}/lib -lx264" ;;
    *includedir*) echo "{self.prefix}/include" ;;
    *) exit 1 ;;
esac
""")
        ask.chmod(0o755)
        self.environment = {"PATH": os.pathsep.join([str(work / "bin"), *os.environ["PATH"].split(os.pathsep)]), "HOME": str(work), "LC_ALL": "C",
                            "MACOSX_DEPLOYMENT_TARGET": MINIMUM, "TMPDIR": os.environ.get("TMPDIR", "/tmp")}

    def run(self, name, *command, folder=None, **environment):
        with open(self.work / f"{name}.log", "a") as log:
            ended = subprocess.run([str(part) for part in command], cwd=folder or self.source[name], env={**self.environment, **environment},
                                   stdout=log, stderr=subprocess.STDOUT)
        if ended.returncode:
            raise SystemExit(f"{name} did not build:\n" + "\n".join((self.work / f"{name}.log").read_text(errors="replace").splitlines()[-25:]))

    @staticmethod
    def part(work):
        """One part, and a line when it is done: a hosted build that stops says where."""
        started = time.monotonic()
        made = work()
        print(f"{work.__name__}: {time.monotonic() - started:.0f} s", flush=True)
        return made

    def make(self, name, *targets):
        self.run(name, "make", f"-j{os.cpu_count()}", *(targets or ()))

    def configure(self, name, *options, **environment):
        self.run(name, "./configure", f"--prefix={self.prefix}", f"--host={self.host}", *options,
                 CC="clang", CXX="clang++", CFLAGS=self.flags, CXXFLAGS=self.flags, LDFLAGS=f"-arch {self.arch}", **environment)

    def cmake(self, name, *options):
        folder = self.work / f"{name}-build"
        self.run(name, "cmake", "-S", self.source[name], "-B", folder, "-DCMAKE_BUILD_TYPE=Release", f"-DCMAKE_INSTALL_PREFIX={self.prefix}", "-DBUILD_SHARED_LIBS=OFF",
                 f"-DCMAKE_OSX_ARCHITECTURES={self.arch}", f"-DCMAKE_OSX_DEPLOYMENT_TARGET={MINIMUM}", "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local",
                 f"-DCMAKE_C_FLAGS={self.flags}", f"-DCMAKE_CXX_FLAGS={self.flags}", *options, folder=self.work)
        self.run(name, "cmake", "--build", folder, "--parallel", str(os.cpu_count()), folder=self.work)
        return folder

    def freetype(self):
        self.configure("freetype", "--disable-shared", "--enable-static", "--with-zlib=yes", "--with-bzip2=no", "--with-png=no", "--with-brotli=no", "--with-harfbuzz=no")
        self.make("freetype"), self.make("freetype", "install")

    def fribidi(self):
        self.configure("fribidi", "--disable-shared", "--enable-static", "--disable-dependency-tracking")
        parts = "SUBDIRS=gen.tab lib"           # its programs need help2man
        self.make("fribidi", parts), self.make("fribidi", parts, "install")

    def harfbuzz(self):
        made = self.cmake("harfbuzz", "-DHB_HAVE_CORETEXT=OFF", *(f"-DHB_BUILD_{part}=OFF" for part in ("SUBSET", "RASTER", "VECTOR", "GPU", "UTILS")))
        self.run("harfbuzz", "cmake", "--install", made)

    def x264(self):
        self.run("x264", "./configure", f"--prefix={self.prefix}", f"--host={self.host}", "--enable-static", "--enable-pic", "--disable-cli", "--disable-opencl",
                 f"--extra-cflags={self.flags}", f"--extra-asflags=-arch {self.arch}" if self.arch == "arm64" else "--extra-asflags=", f"--extra-ldflags=-arch {self.arch}", CC="clang")
        self.make("x264"), self.make("x264", "install")

    def libass(self):
        lib, include = self.prefix / "lib", self.prefix / "include"
        # Newer system fonts, PingFang among them, need a library that macOS has had since 15.4. FreeType asks
        # before using it, so it may be absent.
        fonts = " -Wl,-weak-lhvf" if "-lhvf" in (lib / "pkgconfig/freetype2.pc").read_text() else ""
        # Its parts are inside the one library that both FFmpeg and the app's own renderer load.
        self.configure("libass", "--enable-shared", "--disable-static", "--disable-dependency-tracking", "--disable-fontconfig", "--disable-libunibreak", "--enable-coretext", "--enable-asm",
                       FREETYPE_CFLAGS=f"-I{include}/freetype2", FREETYPE_LIBS=f"{lib}/libfreetype.a -lz{fonts}",
                       FRIBIDI_CFLAGS=f"-I{include}/fribidi -DFRIBIDI_LIB_STATIC", FRIBIDI_LIBS=f"{lib}/libfribidi.a",
                       HARFBUZZ_CFLAGS=f"-I{include}/harfbuzz", HARFBUZZ_LIBS=f"{lib}/libharfbuzz.a -lc++")
        self.make("libass"), self.make("libass", "install")

    def ffmpeg(self):
        cross = ["--enable-cross-compile", "--target-os=darwin"] if self.cross else []
        # The configuration is printed by the program, so no folder of this computer may be in it.
        self.run("ffmpeg", "./configure", "--prefix=/media", f"--arch={self.arch}", "--cc=clang", *cross, f"--extra-cflags=-arch {self.arch} -mmacosx-version-min={MINIMUM}",
                 f"--extra-ldflags=-arch {self.arch} -mmacosx-version-min={MINIMUM}", "--disable-autodetect", "--disable-doc", "--disable-ffplay", "--disable-network", "--disable-debug",
                 "--enable-gpl", "--enable-libx264", "--enable-libass", "--enable-zlib", "--enable-bzlib", "--enable-iconv", "--extra-libs=-liconv", "--enable-videotoolbox", "--enable-audiotoolbox")
        self.make("ffmpeg", "ffmpeg", "ffprobe")

    def espeak(self):
        # A named library keeps CMake from fetching sonic. Only the text side of eSpeak NG is used.
        made = self.cmake("espeak-ng", "-DCMAKE_INSTALL_PREFIX=/media", "-DSONIC_LIB=unused", "-DSONIC_INC=unused", "-DUSE_LIBSONIC=OFF", "-DUSE_LIBPCAUDIO=OFF", "-DUSE_MBROLA=OFF", "-DUSE_ASYNC=OFF")
        return made / "src/espeak-ng", made / "espeak-ng-data"


def libraries(binary):
    own = output("otool", "-D", binary).splitlines()[1:]
    return [name for line in output("otool", "-L", binary).splitlines()[1:] if (name := line.split(" (")[0].strip()) not in own]


def check(files, arch, places):
    """Stop unless every file runs on the promised macOS, alone, and says nothing about this computer."""
    for file in files:
        load = output("otool", "-l", file)
        asks = re.findall(r"^\s*(?:minos|version) (\d+(?:\.\d+)*)$", load.split("LC_BUILD_VERSION", 1)[-1], re.M)[:1]
        if not asks or tuple(map(int, asks[0].split("."))) > tuple(map(int, MINIMUM.split("."))):
            raise SystemExit(f"{file.name} asks for macOS {asks[0] if asks else '(unknown)'}; the app promises {MINIMUM}.")
        if output("lipo", "-archs", file).split() != [arch]:
            raise SystemExit(f"{file.name} is not for {arch}.")
        if outside := [name for name in libraries(file) if not name.startswith((*SYSTEM, "@loader_path/"))]:
            raise SystemExit(f"{file.name} needs {', '.join(outside)}.")
        if re.search(r"cmd LC_LOAD_DYLIB\n.*\n\s*name /usr/lib/libhvf", load):
            raise SystemExit(f"{file.name} would not start before macOS 15.4.")
        if any(place.encode() in file.read_bytes() for place in places):
            raise SystemExit(f"{file.name} contains a folder name of this computer.")


def build(options):
    target = options.folder.resolve()
    target.mkdir(parents=True, exist_ok=True)
    if any(target.iterdir()):
        raise SystemExit("The folder must be empty.")
    if missing := [tool for tool in ("clang", "cmake", "make", *(["nasm"] if options.arch == "x86_64" else [])) if not shutil.which(tool)]:
        raise SystemExit("Install first: " + ", ".join(missing))
    sources = checked(options.sources.resolve(), options.download)
    if options.work:
        options.work.mkdir(parents=True)
    with contextlib.nullcontext(options.work) if options.work else tempfile.TemporaryDirectory() as work:
        made = Build(sources, Path(work).resolve(), options.arch)
        with ThreadPoolExecutor(3) as pool:
            speech = pool.submit(made.part, made.espeak)
            list(pool.map(made.part, (made.freetype, made.fribidi, made.harfbuzz, made.x264)))
            made.part(made.libass)
            made.part(made.ffmpeg)
            espeak, voices = speech.result()
        programs, shared, notices = target / "Helpers", target / "Frameworks/Media", target / "Licenses/Media"
        programs.mkdir()
        shared.mkdir(parents=True)
        ass = shared / "libass.9.dylib"
        copies = {programs / "ffmpeg": made.source["ffmpeg"] / "ffmpeg", programs / "ffprobe": made.source["ffmpeg"] / "ffprobe",
                  programs / "espeak-ng": espeak, ass: made.prefix / "lib/libass.9.dylib"}
        for copy, source in copies.items():
            shutil.copyfile(source, copy)
            copy.chmod(0o755)
            changes = [part for name in libraries(copy) if Path(name).name == ass.name for part in ("-change", name, "@loader_path/../Frameworks/Media/" + ass.name)]
            if copy == ass:
                changes += ["-id", "@rpath/" + ass.name]
            subprocess.run(["strip", "-x", str(copy)], check=True, stderr=subprocess.DEVNULL)
            if changes:
                subprocess.run(["install_name_tool", *changes, str(copy)], check=True, stderr=subprocess.DEVNULL)
            subprocess.run(["codesign", "--force", "--sign", "-", str(copy)], check=True, stderr=subprocess.DEVNULL)
        shutil.copytree(voices, target / "espeak-ng-data")
        for name, (_, _, _, _, texts) in SOURCES.items():
            (notices / name).mkdir(parents=True)
            for text in texts:
                shutil.copyfile(made.source[name] / text, notices / name / Path(text).name)
        check(copies, options.arch, {str(work), str(Path(work).resolve()), str(Path.home())})
        configuration = next(line for line in (made.source["ffmpeg"] / "ffbuild/config.mak").read_text().splitlines() if line.startswith("FFMPEG_CONFIGURATION="))
    info = {"minimumMacOS": MINIMUM, "architecture": options.arch, "configuration": configuration.split("=", 1)[1],
            "parts": {name: {"version": version, "licence": licence, "source": address, **({"commit": X264} if name == "x264" else {"sha256": digest})}
                      for name, (version, licence, address, digest, _) in SOURCES.items()}}
    (target / "media-tools.json").write_text(json.dumps(info, indent=1) + "\n")
    print(f"{target}: {sum(f.stat().st_size for f in target.rglob('*') if f.is_file()) / 1e6:.0f} MB for {options.arch}, macOS {MINIMUM} or later")


def bundle(options):
    """Every source and this script in one archive: what the GPL asks to be offered beside the app."""
    sources = checked(options.sources.resolve(), options.download)
    if options.file.exists():
        raise SystemExit(f"{options.file} exists.")

    def plain(item):
        item.uid = item.gid = item.mtime = 0
        item.uname = item.gname = ""
        return item
    with tarfile.open(options.file, "w") as tar:
        for path in (Path(__file__).resolve(), *sources.values()):
            tar.add(path, f"Protoke-media-tools-source/{path.name}", filter=plain)
    print(f"{options.file}: {options.file.stat().st_size / 1e6:.0f} MB")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    actions = parser.add_subparsers(dest="action", required=True)
    for action, first in (("build", "folder"), ("sources", "file")):
        command = actions.add_parser(action)
        command.add_argument(first, type=Path)
        command.add_argument("--sources", type=Path, required=True)
        command.add_argument("--download", action="store_true")
        if action == "build":
            command.add_argument("--arch", choices=("arm64", "x86_64"), default=platform.machine())
            command.add_argument("--work", type=Path, help="a new folder on a disk with 2 GB free, kept afterwards with the logs")
    options = parser.parse_args()
    (build if options.action == "build" else bundle)(options)


if __name__ == "__main__":
    sys.exit(main())
