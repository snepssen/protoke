# E35 report: cross-platform and release

Increments 1 to 6. E35 is not finished: nothing has run on Windows. Linux ran in an arm64 Ubuntu 24.04 virtual machine with software Vulkan.
No x64 Linux computer, physical Linux or Windows graphics card, hardware encoder outside the Mac, or Windows system was used.

## Increment 1: the shared Swift package on Linux (`16f2d38`)

The shared package builds and passes its tests on Linux again.

## Increment 2: the Linux studio without Python

The GTK client runs the same native studio as the Mac app, inside its own process, through `StudioSession`.
The service starts only when `PROTOKE_BACKEND` names a checkout, and then only for recognition and separation.

- **Now native on Linux:** projects, timing, the live preview, proof clips, director, face, statistics (system SQLite,
  opened at run time), built-in checks, diagnostics, and export with either renderer.
- **Encoders:** a VA-API or NVENC encoder is used only after a two-frame trial that ffprobe confirms. Otherwise libx264.
  Only the trial logic is tested. No hardware encoder has run.
- **Artwork:** WebP and TIFF are converted for the portable renderer. A song without artwork gets a plain background in native-only mode.
- **Portable renderer:** light and vignette were placed for the full-size frame, so small previews were wrong. Against the
  scaled full frame the error fell from 4.69 to 0.49 of 255. Full-size frames are unchanged, except rounding in one case (at most 1 of 255 in 10 pixels).
- **Package:** the archive also carries `App/protoke` and `App/build-info.json`. The launcher names the service only when Python is there.

### Evidence

| Check | Result |
|---|---|
| Swift tests | macOS pass (MLX tests not run), Linux 140 of 140 |
| Python tests | 462, 1 skipped |
| Linux workflow without Python, two songs, both renderers | 43 of 43 |
| GTK window on a virtual display, project and song with timed words | both pass, Python never called |
| Package made by `release.py`'s own Linux step (arm64), opened by its launcher with and without Python | both native, no service |
| Final Mac app, clean sandbox | 52 of 52 |
| Visual baseline | 45 of 45 unchanged |
| Acoustic helper | unchanged |
| Release audit | the same 22 private-path findings |

### Review

Four independent reviews were started. The renderer and scripts part finished with its second opinion. The export and
backend parts finished without one, and the GTK part did not run (usage limit). Their findings and the GTK change were
checked by the author only. Nine findings were fixed, among them a replaced WebP cover shown in its old version, and an active
virtual environment ignored in favour of the system's Python.

### Limits

- Without Python, Linux cannot recognise lyrics or separate vocals: ONNX Runtime for Linux is not included. A timed
  JSON file or a saved project is needed. The app says so.
- The curved face is drawn flat by the portable renderer.
- Windows is unchanged and still uses Python for everything.
- The CI steps were changed but have not run on GitHub.

## Increment 3: new songs on Linux, and the curved visor

- **Preparation:** Linux separates the voice, recognises the words, refines them with the music-lyrics model and reads the
  sounds inside them with the phoneme model, through ONNX Runtime 1.24.2 and the same Swift code as the Mac. No Python.
- **Models:** the same pinned catalogue and downloader. Acoustic setup now looks for the analyser before it downloads 900 MB.
- **Runtime:** `scripts/fetch_runtime.py` gets the official library, pinned by checksum, with its licence and notices.
  `release.py` refuses a Linux package without it, and any package with the acoustic pilot outside macOS.
- **Portable renderer:** the curved visor, a port of the Metal shader. The track is uploaded once and each frame sends only
  its pose. A glyph no longer draws past its slot, a malformed preview request no longer ends the renderer, and
  previews may be up to 4096 pixels wide.

| Check | Result |
|---|---|
| Portable renderer against Metal, all 45 baseline frames, on this Mac's GPU | at most 1 of 255 |
| Curved visor on Linux (software Vulkan) against the Mac, 9 frames | at most 1 of 255 |
| Swift tests | macOS pass, Linux 143 of 143 |
| Linux workflow without Python, saved project | 28 of 28 |
| New 25-second song on Linux without eSpeak NG | 28 of 29: the phoneme stage says `runtime-absent` |
| The same song with recorded eSpeak answers | all four stages succeed, 91 words |
| With a supplied vocal stem, with a lyric sheet | both prepared, 92 and 91 words |
| Stopped during preparation, then restarted | stopped in 2.1 s, nothing left running, then finished |
| Recognised words, Linux against the Mac | 91 of 91 the same |

eSpeak NG is not in the test system. A script gave the answers the Mac's eSpeak NG had given, so the real program has not
run on Linux. For words without a recorded answer the phoneme stage failed, and word timing was kept, as designed.

The first two limits of increment 2 are solved.

## Also found

On the first artwork analysis in a new home folder, Apple's Vision takes about 28 s. Afterwards it takes 0.7 s.

## Increment 4: the E28 workspace on Linux

The GTK window now has the workspaces of the Mac app: Media, Sync, Studio and Export around one permanent preview and
transport, one activity indicator, and one settings panel with model management. The lists of what belongs to a song's
look are shared with the Mac app in `WorkspaceRules`.

| Check | Result |
| --- | --- |
| Window driven on a virtual display (Ubuntu 24.04 arm64 VM, software Vulkan) | 29 of 29 steps, Python never called |
| Steps | prepare, play across workspaces, seek, change the look, direct, regenerate, curved character, correct a word, full screen, export, settings, diagnostics |
| Pictures of each workspace | looked at, light appearance |
| Mac build and tests after sharing the rules | 188 passed lines, no failure |

Not checked in the window: file dialogs, saving a project, relinking, drag and drop, dark appearance, several songs,
model downloads. The backend parts behind them are covered by the workflow check. No physical GPU, no x64.
The Phonetic Review editor remains Mac-only.

## Increment 5: the way to Windows (written, never compiled there)

- **Shared core.** `CPlatform` holds every operating-system call Foundation does not cover (files, links, locks, libraries,
  process control), for POSIX and Windows. `Paths` holds the path rules. No processing was rewritten in C#.
- **Connection.** `protoke studio --serve` now answers requests with an `id` side by side. The WPF window starts
  `protoke.exe` and no longer starts Python.
- **Packaging and CI.** Recipes for a Windows ZIP without Python, and workflows that install Swift, build and test the
  core, and start the package. Never run.

| Check | Result |
| --- | --- |
| Mac Swift tests | Pass |
| Linux Swift tests, before the `--serve` change | 143 of 143, and the 5 new path and file tests |
| Python tests | 462, pass |
| `scripts/serve_check.py`, Mac and Linux arm64 VM | Pass |
| Saved project without Python, Linux VM | 28 of 28 |
| Linux window | Every step passed |
| Any Windows code (C, Swift, C#, batch, PowerShell) | **Not compiled, not run** |

The Windows rules for paths are tested as text on Mac and Linux. An incremental Linux build failed once on a stale plan
after the package gained a target; the next build was clean.

See [the parity matrix](PARITY.md) and [the licence matrix](LICENCES.md).

## Increment 6: the E28 workspace for Windows, and packages

- **Window.** Media, Sync, Studio and Export around the permanent preview, model management, diagnostics, relinking,
  statistics and the face editor. Everything it knows and does is in `Protoke.Engine/Studio`, which has no window code.
- **Shared steps.** Finding songs, palettes, director profiles and status texts come from the engine (`window/` requests),
  not from C# copies.
- **Packages.** Windows and Linux archives hold the licence text of every Rust crate, and the Windows recipe adds
  Microsoft's notices.
- **CI.** The Windows job runs the workspace check against the engine it built.

Three faults in the shared code or the other windows were found and fixed:

- Stopping an export while a separate frame source fed the encoder could end the whole app.
- A composition or direction chosen less than a moment before saving, exporting or changing songs was lost, on every system.
- The Linux check could pass on an old build after a failed one. It now stops.

| Check | Result |
| --- | --- |
| WPF window, compiled for Windows on the Mac | No errors or warnings. **Never opened** |
| `Protoke.Check`: the window's workspace code, Mac engine, portable renderer | 26 of 26 steps |
| The same on a song that is not a project | 25 of 26. The step asked for a saved project; corrected and not repeated |
| Signed Mac app, clean sandbox, saved project | 52 of 52 |
| Signed Mac app, clean sandbox, new song | 51 of 51 |
| Packaged acoustic health | Every configured stage ran, every missing part was reported |
| Visual baseline | 45 of 45 unchanged |
| Acoustic helper | `fbf2e3aa…adcba`, unchanged |
| Mac Swift tests, Python tests | Pass; 462. MLX tests not run |
| Linux window, arm64 VM | 29 of 29 steps |
| Linux archive from `release.py build linux-arm64` | Opens its window without Python; saved project 28 of 28 |
| The same archive, new song | 26 of 27: no eSpeak NG there, so no sounds inside words |
| Project edited on the Mac, saved on Linux, opened on the Mac | Same words, look, seed and stem offsets |
| Model addresses | All files offered with the pinned sizes |
| Release audit | The same 22 private-path findings |

**Not checked:** anything on Windows, x64 Linux, physical graphics cards, hosted CI. In the Linux window: file dialogs,
relinking, drag and drop, dark appearance, several songs and model downloads. The late-direction fix is checked through
the Windows workspace code; the Mac and Linux versions compile and pass their usual checks, which do not try that moment.

The Mac and Linux windows were not looked at again. The Mac window was not driven in this increment.

## Increment 7: hosted machines

The branch ran on GitHub's machines for x64 Linux, x64 Windows and Intel Macs. Everything Windows does for the first
time is new evidence. It is a server without a graphics card, so pictures came from a software adapter.

| Check | Result |
| --- | --- |
| Windows: Swift and C core, WPF window, portable renderer | Compile. Swift tests pass; tests that need a Unix shell are skipped |
| Windows: `Protoke.Check` against the real engine | 26 of 26 steps, export after a stopped export included |
| Windows: Python tests, older projects, browser studio's media check | Pass |
| Windows: package | Built. Its engine answers and its window opens without Python |
| Linux x64: tests, workflow without Python, package | Pass. The packaged window opens |
| Intel Mac: tests, package | Pass. The packaged window opens |
| Apple silicon | No machine was free there. The same code builds and passes its tests on an M1 MacBook Pro |

Faults found there and fixed:

- **Exporting on Windows failed.** The scene compiler gives paths a drive, and the stand-ins for lyrics and face no
  longer matched. The Python reference had the same fault.
- **No preview for a Windows user without libass.** FFmpeg for Windows keeps its own to itself. The package now brings it.
- **The browser studio froze on Windows** when it planned its first scene. One thread waited on the input pipe, and
  loading NumPy then waits with it. A separate job showed the old way hang and the new way work.
- **Xcode 26.6** gave up on four long expressions and crashed on one method reference. Both are rewritten; the
  pilot's features and the picture analysis give the same values as before.
- **The Intel Mac app was not signed inside.** The linker signs programs only for Apple silicon.

**Not checked:** a person using the Windows window, recognition and model downloads on Windows, sound, and any
physical graphics card or hardware encoder on Windows or Linux.
