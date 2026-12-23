# E34 report: Python-free execution

## Increment 1: native voice measurement, and every song keeps its look

**E34 is not finished.** The app still starts the Python service, which runs preparation,
editing, export and saving. This increment removes one numeric part, maps the rest
([NATIVE_ORCHESTRATION.md](../NATIVE_ORCHESTRATION.md)) and fixes look edits that were lost.

### Voice measurement

`ProtokeVoice` measures the voice (loudness and vocal strength), the tempo, and the acoustic
evidence that moves the face and informs the director. The service calls it through
`protoke voice` and uses Python when the tool is missing or fails.

| Comparison with Python | Cases | Identical |
|---|---:|---:|
| Real and synthetic timelines, structures and features | 768 | 768 |
| Synthetic, repeated on the final app | 400 | 400 |
| Audio files | 87 | 84 |

- The three audio differences are one six-channel file, which goes to FFmpeg on purpose.
- The 768 and 87 were run before the last small change, which only refuses impossible times.
- It is not faster: 0.57 s against 0.44 s to measure *Maybe One More*, and 0.19 s each for the tempo.
  The gain is one less part that needs Python.
- Not ported: the waveform and equaliser analysis, and the flat face's subtitle text.

### Looks that were lost

Found while mapping the export path. All predate E34:

- Opening a saved project returned its face and director settings, but not its font, colours, lyric
  position or effects. The first preview then overwrote those with the app's current ones.
- With the Compatibility renderer, look edits made after preparing never reached the export or a saved project.
- With the native renderer, an edit made just before Export, Save or opening another song could be missed.
- Replacing the artwork did not refresh the preview.

Now each song returns its whole look when opened, and the look on screen goes with every
preview, export, save and song change (`app.apply_look`, `StudioModel.commitLook`).

**Change in behaviour:** a font or colour edit no longer carries over to the next song you open in a queue.
Before, it did for songs that were opened and did not for the rest, and face settings never did.

A review of the first version of this fix found that it could itself overwrite a saved look. That
version was never committed.

### Checks

| Check | Result |
|---|---|
| Python tests | 387 run, 1 skipped, 0 failures |
| Swift tests | All suites pass |
| Visual baseline | 45 of 45 frames unchanged |
| Packaged health | 7 of 7 cases |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper | `fbf2e3aa…cba`, unchanged |

**In the signed app:** a copy of the E29 Hybrid project, with its own green, Georgia and centred lyrics,
opened with that look, prepared, and exported 420 of 420 frames in Georgia, centred, with a green face. Its lyric
highlight is not green because the Auto Director picks lyric colours from the artwork.

**Not checked in the app:** an edit followed at once by Export, the Compatibility renderer, switching
songs, saving a project and replacing artwork. The service side of the first four has tests. The
Mac side has none. Linux and Windows were not built.

## Increment 2: speech recognition on Apple silicon without Python packages

**Decision:** Automatic uses MLX on Apple silicon and native ONNX when MLX cannot run or fails.
Every other machine uses ONNX. E34 is still not finished: the service that starts the recogniser,
and the model download, are Python.

`ProtokeMLX` is a port of `parakeet-mlx` 0.8.1 to MLX Swift 0.32.3. It is a separate tool,
`protokehear` (29 MB), so that `protoke` stays small. The Python package remains the reference
and takes over if the tool fails and the package is installed.

### The same words

| Ten recordings, 3,311 words | Result |
|---|---|
| Words identical | 10 of 10 |
| Words and times identical | 9 of 10 |

- In *Always* one boundary moved by one 0.08 s step. The two best step lengths score 11.75974 and
  11.75964 there. The gap is 0.0001, where the median gap in that section is 3.5.
- *Down The Wire* has the same kind of near-tie (0.002) in a part that does not change any word.
- On one real section, features differ from Python by at most 1e-6 and encoder output by 3e-6.
- 12 awkward recordings (very short, silent, clipped, and at the section limits) give the same words.
  Below 0.01 s Python stops with an error. The tool finds no words, or refuses an empty file.

This shows that the port is faithful. It says nothing new about how accurate the model is.

### Speed and memory

One run per song, including loading. The native tool was faster and used less memory on all ten.

| *Maybe One More* (4 min) | Python MLX | Native MLX |
|---|---:|---:|
| Time | 11.8 s | 8.3 s |
| Peak memory | 4,025 MiB | 2,951 MiB |

Earlier reports gave Python MLX 1.4 GB. That was a different measure (resident size, which leaves
out GPU memory). Compare only the numbers in this table with each other.

### Fixed after review

An independent review confirmed nine findings, two with the same cause. A second review of the fixes
raised five more, which I checked by reading and tests instead of a separate verifier. All are fixed.

- **P1:** Automatic looked only for the first recogniser's saved words. A song recognised by ONNX was
  recognised again by MLX, and its hand corrections were dropped. Saved words of either now come first.
- Words saved by any installed version of the Python package are still found.
- A Parakeet whose model is on the Mac comes before one that must be downloaded, and a failed
  download tries the other.
- When the Python package had to step in, the record still named the native tool.
- The build accepts only MLX Swift 0.32.3, and relative paths. Notices and the bill of materials
  list MLX and ONNX Runtime.
- An empty result from one recogniser no longer stops the other, and any error in the first one moves
  on to the next, except a stop.
- Recognising a song again on purpose replaces the older words, also when the fallback did the work.
  The older file is kept with `.replaced` after its name.
- The release script now signs the bundled libraries too. No Developer ID build was made.
- Found separately: Settings would still have installed Python speech packages that are not needed.

**Behaviour to know:** a song with saved words from ONNX keeps them under Automatic. Choose
Parakeet (MLX) to recognise it again.

### Checks

| Check | Result |
|---|---|
| Python tests | 406 run, 1 skipped, 0 failures |
| Swift tests | 99 passed, 3 of them with MLX |
| Visual baseline | 45 of 45 frames unchanged |
| Packaged health | 9 of 9 cases, two of them new: no Python speech packages, and MLX failing |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper in the app | `fbf2e3aa…cba`, unchanged |

**In the signed app:** a 45-second excerpt prepared from the start. The app ran `protokehear` and saved
48 words under MLX Swift. *Maybe One More*, prepared by the earlier Python version, kept its saved
words, and the recogniser did not run.

**Not checked:** the download of a model from Settings, a Mac with 8 GB, macOS 14 and 15, an Intel
Mac, a Developer ID build, Linux and Windows.

### Found on the way, not fixed

- The release script re-signs `protokepilot`, which changes its checksum. The experimental pilot then
  refuses to run in a release archive. The local app is not affected. This predates E34.
- Separated vocals are kept by path and date. A song that is moved or copied is separated again, its
  words can differ, and hand corrections beside it may then no longer apply.

## Increment 3: a native model store

The app now downloads, checks and removes its recognition models itself, without a Python package.
E34 is still not finished: the service that asks for them is Python.

`ModelStore` in `ProtokeProject` holds four models, each pinned to a commit with the size and SHA-256
of every file. It is adapted from `speech-core`'s store (MIT). The service uses it through `protoke models`.

| Model | Size | Licence |
|---|---:|---|
| Parakeet for MLX (first recogniser on Apple silicon) | 2.47 GB | CC BY 4.0 |
| Parakeet for ONNX Runtime | 2.51 GB | CC BY 4.0 |
| Phonemes | 318 MB | Apache 2.0 |
| Music lyrics | 588 MB | MIT |

- **Resume.** A download that is stopped, cut off or killed continues from the last byte on disk.
- **Checks.** A file is put in place only after its checksum matches. Set Up reads installed files again.
- **Shared copies.** Models already in the Hugging Face cache are used where they are. Protoke never
  changes or removes them, and never writes or deletes through a link.
- **Settings** has a progress bar with Stop, and a Manage menu with Check Files and Remove Downloaded Files.
- `HF_ENDPOINT` (a mirror) and `HF_HUB_OFFLINE` are respected.

**Changes in behaviour**
- In the app, preparing a song no longer downloads a recognition model. It could start a 2.5 GB download
  without asking. It now says that the model has to be set up in Settings. Vocal separation is not part of
  the store: where its package is installed, it still fetches a missing model (84 MB for Demucs) by itself.
- The ONNX recogniser on Apple silicon is a component of its own, **Second speech recogniser**. It is optional.

Without the tool (Linux, Windows, a plain checkout) the Python downloads work as before.

### Evidence

`scripts/model_store_check.py` serves this Mac's own model files from a local address. With real weights
it shows: a second installation at the same time is refused, a download ends when its caller ends, a killed and a cut download
finish without fetching a byte twice, a spoiled file is found, wrong bytes are refused and a repair
works. The 2.47 GB speech model installs in about 15 s from that address, checksum included.

An app service that could see only the store's copy, with every Python speech package hidden, recognised
a 45-second excerpt.

### Fixed after review

A review confirmed 21 findings in the first version. All are fixed. The ones that mattered most:

- **P1:** a linked folder inside a model's folder was followed, so removing or repairing the model could
  delete or replace someone else's files.
- **P1:** pressing Prepare while the first model was downloading started a second download of the other one.
- A web page sent by a proxy could become the start of a model file and waste the whole download.
- Hugging Face caches set by `XDG_CACHE_HOME` or `HUGGINGFACE_HUB_CACHE` were not found.
- `--root` without a folder fell back to the real model folder, also for `remove`.
- A damaged own copy was used for recognition although a good shared copy existed.
- After a stopped download, the files could not be removed from Settings.

Three more reviews checked the fixes and confirmed 16 further findings, most of them in the new
code. All are fixed. These would have hurt:

- **P1:** after removing the speech model, songs already recognised lost their saved words and were
  recognised again by another engine. Saved words now count whether or not a model is installed.
- **P1:** after removing the music-lyrics model, opening a saved project replaced its better timing with
  the recogniser's rougher one and overwrote the project's file. The refined words were only in a cache
  that knows files by path and program version. They are now kept in the song's own `.performance.json`
  (`refined`), so they also survive an app update and a moved project. Projects saved before this keep
  their saved performance as it is.
- A short error answer without a length could erase gigabytes that had arrived.
- A download stopped while the server started the file again could block every later try for lack of space.

### Checks

| Check | Result |
|---|---|
| Python tests | 431 run, 1 skipped, 0 failures |
| Swift tests | 115 passed, plus 3 that need the MLX build |
| Store against real weights (`model_store_check.py`) | 11 of 11 |
| Packaged health | 9 of 9 |
| Visual baseline | 45 of 45 frames reproduce |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper checksum | Unchanged (`fbf2e3aa…cba`) |

**In the signed app**, with an empty home folder and models served from this Mac: Set Up showed progress,
Stop kept 672 MB, Set Up continued from exactly there, the model was checked and installed, and
Automatic changed from MacWhisper to Parakeet.

**Not checked**
- The Manage menu was not opened by hand, because the automation cannot open menus in a background app.
  Its requests (Check Files on a good and a damaged file, Remove with and without confirmation) were sent
  to the packaged service instead.
- A real download from Hugging Face. Linux and Windows. A nearly full disk was only tried by a reviewer.

## Increment 4: the window opens without Python

**E34 is not finished.** Preparing, editing, previewing, saving and exporting still use the Python
service. This increment covers steps 3, 4 and 5 of the [plan](../NATIVE_ORCHESTRATION.md).

### What changed

- The window talks to one backend interface (`StudioClient`). The native backend answers first. The
  Python service starts with the first operation that needs it, usually **Prepare**.
- **Native now:** start-up defaults, the model catalogue and set-up, capability checks, FFmpeg discovery, face
  presets and previews, export statistics, Support reports, and finding songs, lyrics and artwork.
- **Native-only mode** (`PROTOKE_NATIVE_ONLY=1`) removes Python completely. An operation that is not native
  yet says so. Nothing falls back silently.
- **Settings > How this session ran** lists who did each part: native, Python or FFmpeg. So does a Support report.
- With the Auto Director on, the lyric colour controls are disabled and say why.
- If the Python service stops by itself, the window says so and can leave the queue.

### Evidence

| Check | Result |
|---|---|
| Same requests to the native backend and the Python service (`studio_oracle.py`) | Identical, with copies of the real presets and statistics, and with synthetic ones |
| `face-presets.json` and the statistics database after the same changes | Identical |
| Native-only (`native_only_check.py`), with a sandbox that refuses to run Python | 33 of 33 |
| Packaged health, fresh audio | 9 of 9 |
| Python tests | 442 run, 1 skipped, 0 failures |
| Swift tests | All pass, including 15 new ones and the 3 MLX tests |
| Visual baseline | 45 of 45 frames unchanged |
| Model store | 11 of 11 |
| Release audit | Only the 22 old private-path findings |

The native-only check opens the window twice, with and without native-only mode. Neither starts Python.
The window reports ready after 0.8 to 1.6 s. The four saved faces, For Posting included, come back exactly.

### Release qualification of the acoustic helper

This is a qualification step of its own. The helper, its models and its thresholds did not change.

- **Problem:** the app accepts the helper only by its exact SHA-256. Signing a release changed those bytes, so
  every release would have refused the acoustic pilot.
- **The app's check is unchanged.** What changed is how a release gets its qualification:
  - An ad-hoc release ships the qualified helper as it is (`fbf2e3aa…cba`).
  - Any other signature is qualified again (`scripts/pilot_release.py`). The program without its signature must be
    the qualified one, and then E24's unchanged archive and fresh-audio comparisons run on the signed file.
  - Without a qualified helper, the release leaves the pilot out and says so.
- **Tested:** a copy re-signed with the hardened runtime (`dda3dea0…fb33`) passed all E24 comparisons, and the app
  accepted it. A full ad-hoc release was built, unpacked and checked.
- `scripts/release.py` now stops when a tool, ONNX Runtime 1.24.2 or MLX is missing from a Mac release.
- **Not tested:** a real Developer ID signature, notarisation and an Intel build.

### Fixed after review

An independent review made 18 findings, and a second agent confirmed 17. All 17 are fixed. The most serious:

- An ad-hoc release would have called any helper "qualified". The qualified checksums are now in the script.
- The release check asked the ONNX library it was built from, not the one in the app.
- The Intel release job would have failed, and the tests could not load on Python 3.10.
- Saving a face could delete another whose name differs only in how an accent is stored.
- After a crash, Support lost the events that led to it.
- Setting up vocal separation was reported as native, although Python did it.

I checked the fixes with tests and by rerunning everything above. There was no second review.

### In the signed app

Two songs, *Maybe One More* and the 7-second pilot clip:

- The window opened with both songs and no Python service. **Prepare** started it.
- One visible lyric line was set on the first song only, followed at once by Export. The video has one line. The second
  song kept its two.
- The export was stopped while rendering. Nothing partial was left. Resuming gave all 14,603 and 420 frames, with
  audio and video within 0.4 ms.
- The first song was saved as a project and reopened. The one-line look came back, and preparing changed no project file.
- In native-only mode the same project opened, and **Prepare** said that it still needs the Python service.

**Not checked in the app:** replacing artwork, going back and forth between songs with different looks, and the
Compatibility renderer. The service side of these has tests.

## Increment 5: projects are saved natively

`ProjectWriter` writes and relinks portable projects. **Save Portable Project** uses it, and Settings counts it as
"Project saving: Native". Python takes over if the tool fails, and is counted as Python. The request still goes through
the Python service, because only the service holds the prepared song (step 7).

A project is now built in a hidden folder and gets its name when it is complete. An interrupted save can no
longer leave something that looks like a project.

| Compared with Python: names, bytes, permissions, shared files | Cases | Different |
|---|---:|---:|
| Made-up songs, two runs, 37 of them refused by both | 1,000 | 0 |
| Saved research projects, portable and referenced, in the final run | 64 | 0 |
| Relinking moved, changed and conflicting files, two runs | up to 160 | 0 |

The comparison found one real fault before it was committed: Foundation stored `ó` in a new file name as `o` plus an
accent, unlike the manifest. A Mac treats them as the same, but Linux and Windows do not.

| Check on the final signed app | Result |
|---|---|
| Python tests | 443 run, 1 skipped, 0 failures |
| Swift tests | 117 run, 0 failures. The 3 MLX tests were not run again |
| Same answers from both backends | Identical |
| Native-only | 33 of 33 |
| Packaged health | 9 of 9 |
| Visual baseline | 45 of 45 frames unchanged |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper | `fbf2e3aa…cba`, unchanged |

**In the signed app:** a song with accents in its name was prepared and saved. All file names match the manifest.
That project was not reopened in the app. There was no independent review of this increment.

## Increment 6: the creative workflow without Python

A project that carries its prepared song can now be opened, edited, saved, reopened and exported while Python is
forbidden to run. This covers steps 6 to 10 of [NATIVE_ORCHESTRATION.md](../NATIVE_ORCHESTRATION.md).

**E34 is not finished.** Preparing a new song still needs Python. In the ordinary mode songs stay with the Python
service, because it can also analyse artwork that is replaced later and find musical sections when the Auto Director
is first switched on. Both are preparation. Native songs are used in native-only mode (`PROTOKE_NATIVE_ONLY=1`).

### What was built

| Commit | What |
|---|---|
| `2bf7d21` | The prepared song as a documented format, `protoke.prepared-song/1`, instead of a Python pickle |
| `15bc45b` | Timing, corrections, the four highlighting modes and lyric subtitles |
| `c28a1d1` | Compositions, both faces, the equaliser, automation and the director's pictures |
| `92a4400` | The song queue: opening, editing, word corrections, saving |
| `1a5442e` | Export: queue, conflicts, both renderers, progress, stopping, retry, sound, publication, statistics |
| `1c04c99` | A sheet that locates a project's moved files |
| `49fb154` | The acceptance test on the packaged app |

**The format and who owns what** are in [prepared-song.md](../../docs/prepared-song.md). In short: the document holds
what preparation found. Hand timing, the look, highlighting and the scene plan stay in the files that already owned
them, so nothing is stored twice. It needs no model, contains no path outside the project, and is checked before use.

**Older projects** open as before, through Prepare, and are not changed. Saving one as a new project writes the
document there. A pickle is never read from a project. Until that is done once, native-only mode cannot open them,
and says so.

### The same results as Python

| Compared | Cases | Different |
|---|---:|---:|
| Songs written, read back, saved and reopened, on three named songs in this last run | 3 | 0 |
| Track and lyric answers, all four highlighting modes, 13 real songs | 990 | 0 |
| The same on 180 made-up songs with overlaps, second voices, locks and untimed words | 11,880 | 0 |
| Compositions after random look changes, 10 real songs | 105 | 0 |
| Answers in whole editing sessions, saved files included, 13 projects | 1,081 | 0 |
| Saved projects, made-up and real | 714 | 0 |
| What FFmpeg is told for beat motion | 60 songs | 0 |

Exports were compared frame by frame on four projects and a batch of three songs with different looks: Artwork, curved face,
Hybrid, Auto Director, seven Compatibility looks, a failing encoder, a failing renderer, existing files, a proof
clip, and stopping and starting again. All pictures were identical, except with beat motion in Compatibility. There
FFmpeg itself does not repeat, so its input was compared instead, byte for byte.

*Maybe One More* in full with the Auto Director: identical pictures, 14,603 frames with 14,603 different times, one
step size, sound and picture ending together. 81.6 s natively, 83.3 s from Python.

Stopping took 0.06–0.13 s with Metal and 0.21–0.74 s with Compatibility. It left no video and no working folder.

### The acceptance test, with Python forbidden and no models installed

`scripts/native_only_check.py --project` on the signed app: open, change lyrics and face, regenerate the scenes where
there are any, switch highlighting, correct a word, save with a last change, close, reopen, export.

| Song | Open | Save | Reopen | Export with Metal | Frames, all at their own time | Most memory |
|---|---:|---:|---:|---:|---:|---:|
| *O Come, Save Me*, 5:04, pilot | 1.7 s | 0.7 s | 1.8 s | 97 s | 18,216 | 475 MB |
| *Single File*, 4:58, vocals only, pilot | 1.3 s | 0.5 s | 1.3 s | 97 s | 17,902 | 444 MB |
| *Verdict Garbage*, 6:18, vocals only, Auto Director | 1.4 s | 0.6 s | 1.4 s | 125 s | 22,678 | 502 MB |
| *Maybe One More*, 4:03, Auto Director | 2.0 s | 0.8 s | 1.9 s | 81 s | 14,603 | 423 MB |
| Three short projects, 5 to 7 s | 0.4 s | 0.04 s | 0.4 s | 2–3 s | 300 to 420 | 92 MB |

Sound and picture ended together in every video. The short projects were also exported with Compatibility: 3–15 s and
about 1 GB. A lyric edit in the preview took 3–16 ms before drawing. Memory counts the studio and its helpers
together, without the window.

In every song the highlighting switch left the timing alone, the corrected word survived reopening, the last change
was in the saved project, and no Python process appeared.

### In the signed app, native-only

- A project whose artwork had been moved opened the **Locate Missing Files** sheet instead of an error. The file
  chooser itself could not be operated by the test tool. The file was located with the same code from the command line.
- The project, with `Zażółć` in its name, then showed its saved Hybrid look. One lyric line, playback, Regenerate and the
  export worked. The video has 420 frames and shows what the preview showed.
- **Not clicked through:** a word correction in Sync, the save dialog, and a Compatibility export. The acceptance test
  covers the same code.

### Found and fixed on the way

- An expressive face crashed a song that has drum or bass stems.
- Saving a reopened project lost the acoustic pilot's record of which sound belongs to which word.
- Compatibility replaced the black or framed background of a composition with a plain crop, since E27.
- A proof clip lost sound-group highlighting.
- The random colour seed was not saved, so a song prepared again could change colour.
- Saving after replacing the artwork kept the analysis of the old picture.

### Checks on the final signed app

| Check | Result |
|---|---|
| Python tests | 459 run, 1 skipped, 0 failures |
| Swift tests | 128 run, 0 failures. The MLX tests were not run again, and that code did not change |
| Same answers from both backends | Identical |
| Native-only | 33 of 33, and the acceptance test above |
| Packaged health | All stages ran |
| Model store | All passed |
| Visual baseline | 45 of 45 frames unchanged |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper | `fbf2e3aa…cba`, unchanged |

There was no independent review of this increment. Linux and Windows were not built.
Two of the named songs, *Single File* and *Verdict Garbage*, were prepared from their isolated vocals, because the
full mixes are not in the research folders.

## Increment 7: new songs without Python

In native-only mode the signed app now takes a new song through the whole workflow: prepare, edit, save, reopen and
export. This is step 11 of [NATIVE_ORCHESTRATION.md](../NATIVE_ORCHESTRATION.md).

**E34 is not finished.** It was proved on the development Mac with Python blocked, not on a clean account. The app still
contains the Python backend, and FFmpeg, libass and eSpeak NG still come from Homebrew.

| Commit | What |
|---|---|
| `808f375` | Musical structure, stem evidence, beats and the artwork analysis |
| `e976f0c` | Lyric sheets, aligning written lines to heard words, the performed timeline |
| `e2e72bc` | The preparation queue: recognition, music timing, phonemes, the pilot, progress, stopping |
| `5b987d9` | Voice separation, with its model in the model store |

### The workflow with Python forbidden, on the final signed app

| | With a vocal stem | Without a stem |
|---|---|---|
| Length | 30 s | 25 s |
| Prepared, nothing cached | 28.0 s | 48.7 s, with separation |
| Stages | All succeeded, pilot included | All succeeded, pilot included |
| Metal export | 10.4 s, 1800 frames | 9.0 s, 1501 frames |
| Compatibility export | 60.1 s, 1800 frames | 51.3 s, 1500 frames |

63 of 63 checks passed, and no Python process appeared. In the window itself, a new song without a stem was prepared
and played with its lyrics and highlighting. Editing, saving and exporting it were not clicked through there.

### The same results as Python

| Part | Result |
|---|---|
| Musical measurements, beats, sections | No differences. A few spectral values differ in the last digits |
| Artwork analysis | Reports and pictures equal |
| Lyric sheets and timelines | 3,279 cases equal |
| Preparing *Maybe One More* in full | 3 preparations, no differences. Cold 134 s native, 111 s Python. After an edit 1.8 s and 6.4 s |

**Separation is deliberately not identical.** The model is the same and the voices agree to 51–59 dB on songs at full
level. The Python separator multiplies by the mix's peak once too often. In a test song with a peak of 0.62 it left 0.38
of the music in the voice, and the native one left none. Words and vocal events then differ too: 13 words against 14 in that song.

| Four 30 s excerpts | Words matching the real stem, of 209 |
|---|---:|
| Native | 198 |
| Python MDX-Net | 196 |
| Demucs | 192 |
| Full mix | 187 |

That is a small sample, and the real stem's words are the recogniser's own, not checked by ear.

Stopping during separation took 0.1 s and left no partial file. A moved and renamed song was ready in 0.3 s.

### Checks on the final signed app

| Check | Result |
|---|---|
| Python tests | 462 run, 1 skipped, 0 failures |
| Swift tests | 0 failures. The MLX tests were not run again, and that code did not change |
| Same answers from both backends | Identical, except the separator list and its component, which differ on purpose |
| Saved projects, sessions, timing, compositions | No differences |
| Exports from both sides | 9 cases agree, two of them deliberate refusals |
| Packaged health | All stages ran |
| Visual baseline | 45 of 45 frames unchanged |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper | `fbf2e3aa…cba`, unchanged |

There was no independent review of this increment. Linux and Windows were not built. The download of the separation
model was not tried, because it was already installed.

### Next

Step 12: no Python in the app, proved on a clean account.

## Increment 8: no Python in the Mac app

This is step 12 of [NATIVE_ORCHESTRATION.md](../NATIVE_ORCHESTRATION.md). The Mac app contains no Python and does not look
for one. A developer can still name a checkout in `PROTOKE_BACKEND` to use its service.

**How it was proved.** First in a sandbox on the development Mac that used the installed models and had no eSpeak NG, so the
phoneme pass and the acoustic pilot could not run there. Then in a real new account with its own downloads, described below.

### What happened to the last Python parts

| Part | Now |
|---|---|
| Director scenes from before E26 | Native. 33 planned looks identical to Python |
| MacWhisper | Native. Tested with stand-ins, not with the real program |
| Built-in checks in Diagnostics | Native, same results |
| Projects from before the prepared-song format | Open natively. Four real ones gave the same words, settings and seed as Python, and their files did not change |
| faster-whisper | Dropped from the Mac app. Words it saved are still used |
| Demucs: drums and bass, quicker voice separation | Not available. Supplied stems work |
| Fallback after a native failure | Gone. The stage reports the failure |

The app can now carry FFmpeg, FFprobe and libass (94 MB of its 180 MB), copied from Homebrew by `scripts/media_tools.py`.
That FFmpeg is GPL. A release build includes it only on request.

### The simulated clean environment

A sandbox denied every Python, Homebrew, the developer tools, the checkout, the real home folder and the other disks.
The app had an empty home folder and a minimal environment.

| Run | Result |
|---|---|
| New song, 25 s, no stem: prepare, edit, save, reopen, Metal export | 50 of 50. Prepared in 35.4 s, 1501 frames |
| Saved project with both renderers, then batch export, stop and restart, diagnostics | 54 of 54 |

Stages without eSpeak NG were reported as `runtime-absent`: phonemes and pilot. Voice, recognition and music timing ran.
An earlier clean run also made the Compatibility export of the new song: 1500 frames, 52 s, 2.9 GB at its peak.

### In the window

With the signed app I prepared the 25 s song, played it with its highlighting, ran the built-in checks and exported it.
The video has 1501 frames, and sound and picture end within 0.3 ms. The export ran the renderer and FFmpeg inside the app.
Saving a project, a word correction, Settings and a Compatibility export were not clicked through. This was the
ordinary account, not the clean environment.

### Checks on the final signed app

| Check | Result |
|---|---|
| Python tests | 462 run, 1 skipped, 0 failures |
| Swift tests | 0 failures. The MLX tests were not run again, and that code did not change |
| Native-only, ordinary environment | 64 of 64 |
| Same answers as Python | Studio, 14 looks, 10 editing sessions, 18 preparations, exports: no differences |
| Packaged health | 8 of 8 cases |
| Visual baseline | 45 of 45 frames unchanged |
| Release audit | Only the 22 old private-path findings |
| Acoustic helper | `fbf2e3aa…cba`, unchanged |

The two export cases with a failing renderer need the separate tool, because the one in the app always uses the renderer
beside itself. There was no independent review. Linux and Windows were not built.

### A real new account, first try

A new macOS account on the same Mac, without Protoke data or models. The user did the steps, and the programs were watched
from the other account. No Python started. Homebrew was still within reach there.

| Step | Result |
|---|---|
| Speech model (2.5 GB) and separation model downloaded | Yes |
| Phoneme model and second speech recogniser | **Failed with 404** |
| Music model | Never tried, because the phoneme model came first |
| New song prepared, a word moved, project saved, app reopened | Yes |
| Exports | Metal 1501 frames, Compatibility 1500, an older project 420 |

The pinned commits no longer serve those files: the phoneme model's `vocab.json` came with a later commit, and the other
repository's history was rewritten. The same bytes are in other commits. The app now downloads them from there, with the same
checksums and model identities. The music model comes first. `scripts/model_addresses.py` asks the servers about every pinned
file. All 12 answer with the right size, and the large ones on Hugging Face with the right checksum.

### Second try

All five models are installed in the new account, downloaded by the app. A song was prepared with the music and phoneme models and exported
(1501 frames, sound and picture 0.3 ms apart). The built-in checks passed, and no Python started.

Settings still said "Model not installed" for the acoustic pilot. That is not a failed download: the pilot's models exist on the
development Mac only and were never offered. Part of them was trained on NUS-48E, which is for research only, and E9 decided
that nothing derived from it is distributed. Settings now says "Experimental, not part of this version".

**E34's exit criterion is met on this Mac**: a new account prepared, edited, saved, reopened and exported a song without Python.
What this did not cover: another Mac, one without Homebrew in a real account, and the warning for apps that are not notarised.

### Next

E35.
