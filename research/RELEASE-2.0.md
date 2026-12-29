# Protoke 2.0: what is left before a release

Written 27 December 2026 (E50), updated through E59, from the code, the reports and the packaged app. The release candidate is a branch on GitHub. "Verified" means it was run, not only read.

## 1. Blocks every release

| | Task | Done when |
|---|---|---|
| 1.1 | Version 2.0.0 in `pyproject.toml`, `workshop/__init__.py`, `diagnostics.py` and `NativeBackend.swift` | **Done** (E51). `release.py` packages under that name |
| 1.2 | Hosted build and tests of the present code | **Done** for E52 to E54. All four systems and the release rehearsal passed on `release-candidate/2.0.0`. With E59 all four systems pass again (29 December 2026), and both Mac archives pass the whole workflow on an M1, Intel through Rosetta |
| 1.3 | The whole workflow by hand from the final archive, on each system that is offered | **Done on Apple silicon** (E52), in the window and in a simulated clean account. Intel through Rosetta only. Windows and Linux by automatic tests only, which is why they are previews |
| 1.4 | Build the archives on GitHub, not on the maintainer's Mac: a local build holds folder names of its disk (`protokehear`) | **Shown** (E52). `release.yml` does it again for the tag |
| 1.6 | The problems the owner found in use: director, effects, lyrics, import | **Built** (E54, E58, E59): new looks, every effect native with a live preview, supplied lyrics kept, an import that asks |
| 1.5 | Release text, then merge to `main` and the `v2.0.0` tag, which makes a draft release | Done. 2.0.0 was published on 29 December 2026, and the public install command installs it on an M1 Mac |
| 1.6 | Version 2.0.1: phoneme results that got lost on Windows, and acoustic-core | Draft made on 29 December 2026, for the owner to check and publish |

## 2. Blocks the optional sound timing only

A 2.0 without it is not held up by anything here. The Mac app offers it in Settings; Windows and Linux show neither the switch nor the row.

| | Task | State |
|---|---|---|
| 2.1 | Model, manifest, credits and both licence texts as one versioned set | Ready: `runs/e50/package/word-sounds/1.0.0`, made by package50.py |
| 2.2 | Install, check, repair and remove it through Settings | Works from a staged address, see the report |
| 2.3 | Publish it: a GitHub release named `sound-timing-1.0.0` with the five files, then their address in `ModelCatalogue.wordSounds` | **Done** (29 December 2026), on the owner's word. It is marked as a pre-release, so that the install script never takes it for Protoke. `PROTOKE_WORD_SOUNDS_SOURCE` still names another address, for tests |
| 2.4 | The licence of the model: MIT, with credits to VocalSet (CC BY 4.0) and NB Tale (CC0) | **Done.** The owner chose MIT, subject to provenance. provenance51.py followed the file back to every training clip and found only those two sets and generated voices |
| 2.5 | A look at the new Settings row and switch in the window | **Done** (E52) |
| 2.6 | Accuracy on singing | Confirmed on one unseen singer with known sounds and edges: 96.3 % of the shown cuts within 50 ms (E50). Whole songs are not confirmed. It stays experimental and off by default |

It also needs the phoneme model (318 MB, already a managed download) and eSpeak NG, which the Mac app now brings. Words that are not surely English stay whole, because sounds and letters are looked up as English.

## 3. Blocks one system

| | System | Task |
|---|---|---|
| 3.1 | macOS | **Media tools for macOS 14: done on Apple silicon** (E51). [media_tools.py](../scripts/media_tools.py) builds FFmpeg 9.0.1 with x264, libass and eSpeak NG from seven pinned sources. Every file in the app says 14.0, and `release.py` refuses one that asks for more. The Intel build passes on GitHub and through Rosetta, not yet on an Intel Mac |
| 3.2 | macOS | **Try it on macOS 14 or 15**, on another Mac or a virtual one. Never done |
| 3.3 | macOS | **Signing: later, does not block 2.0.** The owner will buy the Apple Developer membership later. Until then the app is signed ad hoc, and [install.sh](../install.sh) checks the download, removes the download mark and says so. The release workflow signs and notarises once five secrets exist ([release guide](../docs/build-and-release.md)) |
| 3.4 | Windows | Use the window by hand on a real PC: recognition, model downloads, sound, Compatibility export |
| 3.5 | Windows | **Source and licences of the libass parts:** the build names the licence of each part and packs the source of the GPL and LGPL ones ([windows_libass.py](../scripts/windows_libass.py)). `release.py` refuses a release without it |
| 3.6 | Windows, Linux | Renderer and hardware encoders on a real graphics card |

## Decisions of the project owner

Made on 27 December 2026.

| | Decision | State |
|---|---|---|
| 1 | FFmpeg: our own build for macOS 14, bundled with its licences | Done for Apple silicon. Its complete source is one file, published beside the app. The release workflow makes it and refuses to go on without it |
| 2 | eSpeak NG without Homebrew | Done on the Mac: the app brings it. On Linux and Windows it is still installed separately |
| 3 | Separation model: distribute it as its developers permit, with credit | Settled. An optional download from their own address, checked and credited. No cleaner model was found |
| 4 | Signing and notarisation | After 2.0. Until then the install script removes the download mark, as Gateway Forge's does |
| 5 | Windows and Linux are previews until someone has used them on real hardware | Said in the README, the website, the package guide and the release notes |
| 6 | Sound timing is an optional, experimental part. Model: MIT, as a versioned GitHub release | [Published](https://github.com/snepssen/protoke/releases/tag/sound-timing-1.0.0) |
