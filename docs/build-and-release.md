# Build and release Protoke

The Mac, Linux and Windows applications are native and contain no Python. The Windows application is tested on GitHub's hosted machines and has not been used by hand yet. All of them use FFmpeg. The browser studio and command-line renderer use the Python service.

## Platform capabilities

| Capability | macOS Apple silicon | macOS Intel | Windows x64 | Linux x64 |
| --- | --- | --- | --- | --- |
| Desktop UI | SwiftUI, macOS 14+ | SwiftUI, macOS 14+ | WPF, .NET 10 Desktop Runtime | GTK 4 with GStreamer, built on Ubuntu 24.04 |
| Studio, FFmpeg rendering and existing projects | Native | Native, hosted tests | Native, hosted tests | Native, hosted tests |
| Shared Swift core | Native | Native | Native, reached through `protoke.exe` | Native through the GTK client |
| Release artifact | ZIP with app bundle | ZIP with app bundle | ZIP with the .NET and Swift runtimes and libass | Portable tar.gz with statically linked Swift runtime |
| CPU ONNX fixture | Comprehensive CI | Comprehensive CI | Comprehensive CI | Comprehensive CI |
| Optional recognition | MLX, ONNX Parakeet or MacWhisper | ONNX Parakeet or MacWhisper | ONNX Parakeet, not tried yet | ONNX Parakeet |

Native Core ML and native IPA ONNX alignment are experimental in the phonetic integration source. Core ML requires a compatible Mac model. Regular packages omit the optional native ONNX binary dependency. Windows ARM64 and Linux ARM64 have no native package or startup verification in this matrix. Intel macOS uses a real x64 runner. The matrix tests the host OS versions named below. It does not certify older OS releases, GPU acceleration, Linux distributions beyond the stated baseline, or real-world recognition quality.

## Build from source

Clone the repository and run the commands below from its root. All need a build of FFmpeg that includes FFprobe, libass and libx264. To run the packaging helper use Python 3.11+. The release workflows use Python 3.13, .NET SDK 10.0.405 on Windows and Xcode 26.6 on macOS, and the Swift 6 toolchain supplied by the Ubuntu runner image.

### macOS

Install Xcode or the Command Line Tools with Swift 6. Only the packaging helper needs Python. Install the full FFmpeg build and then compile the app.

```sh
brew install ffmpeg-full
swift test --package-path macos
./macos/build.sh --open
python3 scripts/release.py build macos-arm64 dist/release
```

On an Intel Mac substitute `macos-x64` in the last command. Choose a native shell on Apple silicon. A local build finds FFmpeg and eSpeak NG on the host. A release needs its own, built from pinned sources for macOS 14. This needs CMake, and nasm on an Intel Mac:

```sh
python3 scripts/media_tools.py build MEDIA_FOLDER --sources SOURCE_FOLDER --download
PROTOKE_MEDIA_TOOLS=MEDIA_FOLDER ./macos/build.sh
python3 scripts/media_tools.py sources Protoke-2.0.1-media-tools-source.tar --sources SOURCE_FOLDER
```

FFmpeg with x264 and eSpeak NG are GPL programs. Whoever publishes such an app must publish that source archive beside it. The release workflow does this and refuses to assemble a release without it.

### Windows

Install Swift 6.2.4, Rust 1.91.1, the .NET SDK pinned in [global.json](../global.json), Python for the build scripts, and an FFmpeg build with libass and libx264. CI uses Chocolatey package `ffmpeg` 7.1.1. Open a new PowerShell so changes to PATH take effect.

```powershell
$env:PROTOKE_ONNX_LIBRARY = python scripts/fetch_runtime.py windows-x64 onnx
C:\msys64\usr\bin\pacman.exe -Sy --needed mingw-w64-ucrt-x86_64-libass
python scripts/windows_libass.py libass --sources Protoke-2.0.1-windows-libass-source.tar
$env:PROTOKE_LIBASS_FOLDER = "$PWD\libass"
$env:PATH += ";$PWD\libass"
.\windows\start.bat
python scripts/release.py build windows-x64 dist/release
```

The ZIP carries Protoke's tools, ONNX Runtime, libass from [MSYS2](https://www.msys2.org) and the Swift and .NET runtimes. It needs FFmpeg, and no Python. Windows and Linux archives hold the licence of every Rust crate, so the build needs `cargo` even when `PROTOKE_PORTABLE_BINARY` names a finished renderer.

### Linux

Install Swift 6 for Ubuntu 24.04 and add it to PATH. The following packages cover the build, render and playback requirements on that distribution.

```sh
sudo apt install python3 pkg-config libcurl4-openssl-dev libgtk-4-dev libgstreamer1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good ffmpeg fonts-dejavu-core
swift test --package-path macos
./linux/start.sh
PROTOKE_ONNX_LIBRARY="$(python3 scripts/fetch_runtime.py linux-x64 onnx)" python3 scripts/release.py build linux-x64 dist/release
```

Extract the resulting tar.gz and run `./Protoke/Run-Protoke.sh`. The archive needs a compatible glibc and the host libcurl, GTK, GStreamer and playback plugins. An AppImage still needs a compatible glibc baseline and testing of the GTK/GStreamer integration across target distributions. Start with the Ubuntu-based archive and expand the distribution set after testing that dependency boundary. [Swift installation](https://www.swift.org/install/) · [AppImage packaging guide](https://docs.appimage.org/packaging-guide/index.html).

### Models and troubleshooting

- With local timed JSON and media, rendering needs no model. Install models separately while online if you need transcription or stem separation. See the [README engine table](../README.md#transcription-engines) and use `./setup.sh` or `setup.bat`. Treat each checkpoint's terms separately.
- To diagnose FFmpeg, run `ffmpeg -filters` and look for `subtitles`. Run `ffmpeg -encoders` and look for `libx264`. Confirm that `ffprobe -version` also works. The macOS build resolver checks the Homebrew full build and can use it even if the minimal FFmpeg appears first on PATH.
- On Linux use `pkg-config --modversion gtk4 gstreamer-1.0` to check the native dependencies. Install the base and good GStreamer plugins for playback. In CI the GTK startup smoke runs under Xvfb.
- On Windows use `dotnet --list-runtimes` to check for `Microsoft.WindowsDesktop.App 10.0.x`. The release ZIP carries that runtime.
- Keep the private full-song benchmark local. In a checkout with the phonetic implementation, activate its Python environment with NumPy installed, then use `python3 scripts/capture_protoke_corpus.py --help` and `python3 scripts/benchmark_protoke_projects.py --help` to configure the input and results on that machine.

## Test categories and runners

| Gate | Checks |
| --- | --- |
| Pull request and default-branch push | Python suite on each OS, source release audit on Linux, Swift suite on Apple silicon, WPF compile on Windows, legacy Sync compatibility, Linux offline media integration |
| Comprehensive manual run | Routine suite plus macOS Intel, portable Swift tests on Linux, Python 3.10 compatibility, FFmpeg integration on each target, tiny CPU ONNX model, package content/signature and extracted native startup checks, release assembly and checksum rehearsal |
| Acoustic timing and render regression | Locally generated PCM, Unicode repeated lyrics and legacy timing, orientation and dimensions, pulse and word-highlight timing. The comprehensive run adds the retained syllable frame verifier on revisions containing the feature |
| Offline | Local service and generated media with a Python socket guard allowing loopback. CPU ONNX uses an embedded model and explicit local input |
| Optional model and Apple inference | Explicit manual workflow, separate from ordinary CI. The Mac Core ML smoke creates a small local model and verifies resampling, offset, cache and integrity without downloading a checkpoint. The native IPA job downloads a pinned, checksummed Apache-2.0 checkpoint (about 318 MB) before running inference on generated audio. It compares cold and warm cache results |
| Optional hardware/performance | Real GPU/ANE, audio devices and full-song accuracy stay in local benchmarks. Hosted smoke tests verify application/service startup and CPU inference |

The hosted matrix uses `ubuntu-24.04` (x64), `windows-2025` (x64), `macos-26` (arm64) and `macos-26-intel` (x64). PR and main runs cancel superseded work for the same branch and event. Use **Actions → tests → Run workflow** and leave **comprehensive** enabled for all four packages. Enable weekly comprehensive checks with the repository variable `PROTOKE_SCHEDULED_CHECKS=true`. Hosted checks can queue separately from their execution time. [GitHub-hosted runner architectures](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

Run the stand-alone checks locally with `python3 scripts/check_release.py`, `python3 scripts/ci_check.py legacy` and `python3 scripts/ci_check.py backend`. With Python 3.13 and the hashed dependencies in `release/requirements-ci.lock`, run `python3 scripts/ci_check.py ort`. The Python guard catches application-level DNS and outbound socket attempts. It allows the native app and backend to communicate over loopback. The render fixture checks positions, timing and colours with tolerances so font rasterization may vary. On sixth-pass sources the same fixture includes an unresolved occurrence and renders without an approval step.

Python CI uses architecture-specific wheels and an OS-, architecture- and lock-based pip cache. Swift core and the GTK app use local packages, and [acoustic-core](https://github.com/snepssen/acoustic-core) at an exact version. The experimental Swift ONNX wrapper uses a pinned revision only in its explicit job. Linux system packages follow the Ubuntu repositories. macOS CI uses checksummed, architecture-specific FFmpeg and FFprobe builds from the ffmpeg-static b6.1.1 release. Local macOS builds can use Homebrew. [Pinned CI media tools](https://github.com/eugeneware/ffmpeg-static/releases/tag/b6.1.1). `BUILD.json` records observed tool versions for investigation. The commands reproduce the package structure and validation against a given source revision. OS toolchain, signatures, timestamps and package feeds can change archive bytes.

## Draft a release

1. Run comprehensive CI on the intended revision, review platform smoke results and scan the [dependency inventory](../release/THIRD-PARTY-NOTICES.md). Use a new version in `pyproject.toml` and create the matching `vMAJOR.MINOR.PATCH` tag on a commit in the default branch history.
2. Push that tag explicitly. To retry an existing tag use **Actions → draft release → Run workflow** on the default branch and supply the tag. The workflow rejects mismatched versions and tags outside the default branch history.
3. Review the draft, its four verified archives, the two source archives and `SHA256SUMS`. Each archive includes `BUILD.json`, a CycloneDX SBOM for bundled code, notices and startup instructions. Update the release notes with user-facing changes and verify the downloads on the intended systems before publishing manually. [GitHub Releases](https://github.com/snepssen/protoke/releases).
4. Keep the prior downloadable assets available. If a package regresses, restore the prior download recommendation and tag a corrected version without moving the original tag.

Release build and verification jobs use read-only repository access. The final job alone receives write permission to create a draft. The same packaging commands can prepare a signed draft independently on trusted build hosts.

| Platform | Default artifact | Optional public signing |
| --- | --- | --- |
| macOS | Ad hoc signed for development | Import the Developer ID Application certificate and private key into the signing keychain. Set `PROTOKE_CODESIGN_IDENTITY` to that identity. For notarization, store Apple notary credentials with `xcrun notarytool store-credentials` and set `PROTOKE_NOTARY_PROFILE` to that profile. The packager submits, staples and validates the app. [Apple distribution and notarization](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/) |
| Windows | Unsigned | Install SignTool from the Windows SDK and make a trusted code-signing certificate and key accessible in the user's signing store. Set `PROTOKE_AUTHENTICODE_THUMBPRINT`. The packager signs, timestamps and verifies the executable. [Microsoft SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool) |
| Linux | Unsigned | The release provides SHA-256 integrity hashes. |

The release workflow signs and notarizes the Mac apps by itself once these repository secrets exist. Without them it signs ad hoc, as before. macOS then refuses a downloaded copy until its owner allows it. [install.sh](../install.sh) checks the download and removes that mark, and says so. It reads the newest published release, so publish the draft soon after the merge: the website already names the script.

| Secret | What it holds |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | The Developer ID Application certificate with its private key, exported from Keychain Access as `.p12` and encoded with `base64` |
| `MACOS_CERTIFICATE_PASSWORD` | The password chosen for that export |
| `NOTARY_KEY_P8` | The text of an App Store Connect API key (`.p8`) with the Developer role |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | The key's ID and the issuer ID shown beside it |

A Developer ID certificate needs a paid Apple Developer membership. An Apple Development certificate cannot sign an app for other people. Checks of branches and pull requests never receive these secrets.

## Before version 2.0

The native migration is done: the app runs without Python on macOS and Linux, and the Windows package contains none. What is left is listed in [research/RELEASE-2.0.md](../research/RELEASE-2.0.md).
