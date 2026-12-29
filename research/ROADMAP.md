# Protoke 2.0 native roadmap

The persistent plan. Update it after every increment. It supersedes the stage table in `research/e28/MIGRATION_ROADMAP.md`, which keeps its principles.

**Goal:** an ordinary user runs Protoke with no Python installation, virtual environment, pip or bundled interpreter. Python may remain for research, model conversion, benchmarks, development tools, reference oracles and tests. FFmpeg remains a supported Compatibility component throughout. Removing Python and removing FFmpeg are separate objectives.

## Where shared code lives

- **`ProtokeProject`** (Swift, Foundation only): projects, discovery, model qualification, helper execution, locations, JSON that keeps key order.
  - The macOS and Linux clients link it.
  - The `protoke` CLI exposes it as JSON. This stable interface lets the Windows client, scripts and future Acoustic Core consumers reuse it without a second implementation.
- **`ProtokeCore`**: client state shared by the macOS and Linux clients, and workspace rules.
- **`ProtokeComposition`**: the recipe contract that the preview and export both consume.
- **`ProtokeAcoustics`, `ProtokePhonetics`, `ProtokePerformance`**: the one acoustic engine. Do not duplicate it.
  Its state is in [ACOUSTIC_CAPABILITY_LEDGER.md](ACOUSTIC_CAPABILITY_LEDGER.md) and [ACOUSTIC_ARCHITECTURE.md](ACOUSTIC_ARCHITECTURE.md).
- **`portable/`** (Rust, wgpu): the renderer for Windows and Linux.
- **Windows:** WPF stays the user interface. Platform-independent processing reaches it through the `protoke` CLI and service contract, not a C# rewrite. Swift on Windows builds the whole core.

The contract stays fixed throughout: the Python service's HTTP API stays valid while any client depends on it. Each native piece replaces one responsibility behind the same JSON.

## Status by stage

| Stage | Pass | Scope | Status | Exit evidence |
|---|---|---|---|---|
| Visual baseline freeze | E29 | Reference frames for Artwork, one and two lines, curved Matrix, Hybrid, both director styles, flat and curved For Posting | **Done** | `scripts/visual_baseline.py`, `research/e29/visual-baseline.json`: 45 frames, deterministic. The E28 renderer differs only on the three curved cases |
| Project read and open | E29 | `portable_project.read/location/inspect/open_track` | **Done** | 62 manifests in parity with Python: 21 saved E11–E28 projects, 41 corrupt or unusual |
| Track and asset discovery | E29 | `track_assets`, `/api/assets`, folder scan, project imports, pasted lyrics | **Done, used by the macOS app** | 41 tracks and 3 folder scans in parity. The Mac's Add Songs and Add Folder no longer call the service |
| Model qualification | E29 | E24 sealed identities: helper, eSpeak NG, weights | **Done (read-only)**, CLI only | The `acoustic-status` command. Unit tests for the missing pieces |
| Helper execution | E29 | Deadline, cancellation, stderr tail | **Done**, not yet driving production helpers | Unit tests: exit, timeout, cancel under 5 s |
| JSON persistence | E29 | Byte-identical writes, atomic replacement | **Done** | 147 Python-written sidecars round-trip byte for byte |
| Project save and relink | E34 inc. 5–6 | `portable_project.create`, `relink`, stem inventory, `.visual.json`, the prepared song | **Done** | `scripts/project_save_oracle.py`, `scripts/prepared_song_oracle.py` |
| Face presets, usage log, diagnostics bundle | E34 inc. 4 | `face_presets`, `render_usage`, `diagnostics` | **Done** | `scripts/studio_oracle.py` |
| Dependency-aware invalidation | E30 inc. 1 | The face track keyed by the settings it reads. The curved visor split into cached motion and a cheap header | **Done** | Full-song look edits: Artwork 7 ms, curved face 8–58 ms (was 3.0 s), lyric-only edits with a flat face 12 ms (was 2.1 s), in the service. In the app, 0.02–0.10 s plus 0.06–0.09 s install. Cached output byte-identical to a fresh build (`tests/test_face_identity.py`, end-to-end hash) |
| Flat face edits | E30 inc. 2 | The flat face split into cached motion (`face_render.face_motion`) and a cheap rendering pass (`render_face_ass`) | **Done** | Flat face colour, glow, position and line-count edits 0.11 s (were 2.1 s). The face-size slider 0.55 s. Output byte-identical to the previous `face_render` on 16 combinations and to a fresh service end to end |
| Lyric presentation and recipe builder | E30 inc. 3 | `lyrics_engine`, `karaoke_timing`, `lyric_sync`, the recipe in `render_composition` | **Done** (E34 inc. 6), used for prepared projects in native-only mode | `scripts/song_oracle.py`, `scripts/composition_parity.py`: identical answers, tracks and recipes |
| Director and automation | E31 | `director`, `director_inputs`, `visual_automation`, `music_structure` | **Done** (E34 inc. 7 and 8), including scenes made before E26 | Plan JSON identical per seed. E27 layout tests |
| Character performance | E32 | `face_*`, `performance_evidence`, `face_audio`, `party_motion`, `audio_visuals` | **Done**: poses, both faces, subtitle text, beat motion, equaliser, vocal measurement and evidence native. Measuring beats and bands belongs to preparation | For Posting frames bit-identical in `visual_baseline`. No generic idle mouth |
| Audio and model runtime | E33 | Parakeet TDT on ONNX Runtime, mel frontend, model store, AVFoundation decode and mux, optional native separation | In progress: Parakeet TDT and mel frontend native, identical to `onnx-asr` on 11 recordings. Music-lyrics and phoneme passes and the pilot's highlighting restored, with a record of every stage per song (`ACOUSTIC_CAPABILITY_LEDGER.md`). Audio decoding, vocal measurement, the model store and voice separation native on macOS. Drums and bass cannot be separated in the Mac app | Word timings within 10 ms of `onnx-asr`. Checksummed, resumable, removable models |
| Python-free execution | E34 | Native orchestration, job queue, progress and cancellation. Plan: [NATIVE_ORCHESTRATION.md](NATIVE_ORCHESTRATION.md) | **Done** on macOS. The app contains no Python, and the workflow passed in a simulated clean environment and in a real new account with its own downloads | Clean account, no Python on PATH: every operation in the brief, including batch and diagnostics |
| Cross-platform and release | E35 | Linux and Windows workspace, curved wgpu, CI, packaging, release audit | In progress: Linux is complete in a virtual machine. The Windows window compiles; nothing has run on Windows | CI on every platform. Physical-hardware limits documented |
| Distributable acoustic engine | E36 | Provenance, eligible training data, replacement weights for the acoustic pilot | In progress on a local branch: all weights need replacing, no algorithm does. A clean set trained on real voices beats the pilot on real singers but not on the songs, so it is not shipped. See the report | Clean weights at least match the pilot on unseen real singers Increment 3: `real-3` is an opt-in profile on the research branch. It is still behind the pilot on the songs. Increment 4: joining sounds into syllables works on licensed voices but not on the songs, where edges are missed before joining. |

## Dependency order

1. Project save/relink, face presets and the diagnostics bundle (E29 increment 2). These complete project I/O, so that opening and saving never need Python.
2. The recipe builder (E30 increment 3) is the largest step towards a Python-free edit loop. E30 increment 1 showed it is not the latency problem: lyric styling and the recipe take 3–30 ms on a full song. The cost was the face track, rebuilt on every edit. Once it is native, a prepared project can be reopened, edited live and exported without Python. Its inputs are the saved timing sidecars plus the director plan and face track that Python has already written.
3. Director (E31) and character performance (E32) make Regenerate and face changes native. Together with E30, the whole creative loop is native.
4. The audio and model runtime (E33) makes preparation native, starting with songs that already have timed lyrics and stems, then ASR, then optional separation.
5. Orchestration (E34) comes last, because it connects the rest.

**After any change to the build, packaging, ONNX Runtime or models, run `scripts/packaged_health.py` on the final app.** Tests of the source tree did not catch the stages lost between E23 and E33.

**Next increments, in order:**
1. **Done, E34 increment 1.** Native vocal measurement (`face_audio`) and evidence (`performance_evidence`) on top of the native decoder. The flat face's subtitle text is the last Python in E32.
2. **Done, E34 increment 2.** Native MLX recognition on Apple silicon, with native ONNX behind it.
3. **Done, E34 increment 3.** Native model store: pinned downloads, checksums, resume and removal.
4. **Done, E34 increment 4.** The window opens and runs its stores without Python, behind one backend interface.
5. **Done, E34 increment 5.** Projects are saved and relinked natively.
6. **Done, E34 increment 6.** The prepared-song document, timing, subtitles, compositions, sessions and export (steps 6–10). It includes E30 increment 3 and the generated images of E31.
7. **Done, E34 increment 7.** Native preparation of new songs (step 11): musical structure, artwork, lyric alignment, the queue and voice separation. The rest of E31 is in it.
8. **Done on macOS, E34 increment 8.** No Python in the app (step 12). It can carry its own FFmpeg and libass. eSpeak NG is still Homebrew's.
9. **Done, E34.** A real new account downloaded the models and made a video. **Next:** E35.
10. **Done, E35 increments 1 to 4.** Linux prepares, edits and exports songs without Python, in the E28 workspace. Increment 5 wrote the Windows core and connection, increment 6 the E28 workspace in WPF, increment 7 ran them on GitHub's Windows machines. **Next:** people trying it on their own computers. See [the handover](e35/HANDOVER.md).
11. **Done, E49.** The display rules of sound timing. Its learned judgement of cuts is ported but not used.
12. **Done, E50.** Sound timing passed on one unseen singer and is an optional model installed from Settings, published on 29 December 2026 as [`sound-timing-1.0.0`](https://github.com/snepssen/protoke/releases/tag/sound-timing-1.0.0). Further acoustic research belongs to Acoustic Core.
13. **Done on this Mac, E51.** Release engineering: own media tools for macOS 14, version 2.0.0, signing prepared, other languages kept whole (report).
14. **Done, E52.** The hosted release candidate: archives for all four systems built on GitHub, an installer, Windows licences settled. **Next:** the `v2.0.0` release ([RELEASE-2.0.md](RELEASE-2.0.md)).
15. **Done, E53.** Fixed Focus: the sung text in one place, upcoming text in a box beside it.
16. **Done, E54.** Supplied lyrics keep their words, and the import asks what the files are.
17. **Done, E55 to E57.** Studies of effects that follow single instruments, outside the app.
18. **Done, E58.** Those looks in the app: a saved performance score, a stage drawn in linear light by Metal and wgpu, a dancing character, and artwork that always fills its frame.
19. **Done, E59.** Every effect drawn natively with a live preview, a switch and a strength for each, Absurdity, a choice of export folder. The Musical automation presets are retired; songs saved with one keep their look.

**What E34 must keep.** A native orchestrator replaces `app.prepare_item`, so it takes over these rules:
- Each song keeps its own look. The look on screen goes with every preview, export, save and song change.
- The four timings stay apart: recogniser, acoustic support, published, displayed.
- Hand timing is never moved. A song with corrections still gets vocal evidence.
- Every stage reports one status from `stage_health.py`, with its model and runtime.
- The runtime version is part of every inference cache key.
- `packaged_health.py` must pass unchanged against the native service, on a Mac without Python.

## Risks and open decisions

- **Decided: recognition on Apple silicon without Python.** Automatic uses the native MLX port (`protokehear`), and native ONNX when MLX cannot run or fails. Other machines use ONNX.
- **Decided: separation and the Compatibility renderer both stay.** Native separation with managed models comes with native preparation. FFmpeg stays. See `NATIVE_ORCHESTRATION.md`.

- **Decided: Windows uses the `protoke` tool.** WPF will run `protoke.exe studio --serve` and exchange JSON lines with it. No C ABI. The Swift package compiles and passes its tests there. Keep platform-independent logic out of C#.
- **Unicode case folding.** Native file matching uses Foundation's folding and matches Python on the tested names (ß, ﬁ, Ⅻ, ǅ, accents, full width). Turkish dotted İ has not been checked against Python on Linux's Foundation.
- **Recipe float formatting.** E30 needs byte-identical recipes. `OrderedJSON.pythonRepr` already matches Python on 23 edge values.
