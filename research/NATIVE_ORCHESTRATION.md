# Native orchestration plan (E34)

What ran in Python, and the order in which it was replaced. From a full read of the
service, the preparation path, the editing and export path and the Mac client at `a841f97`.
Sizes are estimates from reading the code. Update this file as pieces land.

**State:** the Mac app contains no Python and never looks for it (steps 1 to 12). A new song is prepared, edited,
saved, reopened and exported in a simulated clean environment and in a real new macOS account, which downloaded its
own models. The browser client still uses the Python service.

## Decisions the user has to make

1. **Decided: automatic recognition on Apple silicon.** The MLX path is ported (`ProtokeMLX`,
   the `protokehear` tool). Native ONNX takes over when MLX cannot run or fails.
2. **Decided: separation and the Compatibility renderer.** Both stay. Automatic separation is a planned
   part of 2.0 with models as optional managed downloads (requirements below). The Compatibility
   renderer stays on FFmpeg, and starting FFmpeg moves into the native backend (step 10).

## Order

| # | Step | Size | Proof |
|---|---|---|---|
| 1 | Voice measurement and evidence | M | **Done** (E34 increment 1): `scripts/voice_oracle.py` |
| 2 | Model store in `ProtokeProject`: pinned files, SHA-256, resume, progress, removal | M | **Done** (E34 increment 3): `ModelStoreTests`, `scripts/model_store_check.py` |
| 3 | Backend protocol behind the `StudioAPI` call sites, with the same `Codable` types | M | **Done** (E34 increment 4): `scripts/studio_oracle.py`, `ProtokeBackendTests` |
| 4 | Open the app without a service: defaults, catalogues, FFmpeg check, settings rules | S | **Done** (E34 increment 4): `scripts/native_only_check.py` |
| 5 | Small stores: face presets, export statistics, diagnostics | M | **Done** (E34 increment 4). Native exports record their own statistics |
| 6 | Project save, relink and the sidecar writers | M | **Done** (E34 increments 5 and 6): `scripts/project_save_oracle.py`, `scripts/session_oracle.py`, `ProjectWriterTests` |
| 7 | A versioned JSON document for a prepared song, replacing the Python pickle | L | **Done** (E34 increment 6): [prepared-song.md](../docs/prepared-song.md), `scripts/prepared_song_oracle.py` |
| 8 | Timing core: transcript, corrections (`Draft`), published and displayed words | L | **Done** (E34 increment 6): `scripts/song_oracle.py` |
| 9 | Lyric subtitle writer and recipe builder, calling the native planner and character code in process | L | **Done** (E34 increment 6): `scripts/composition_parity.py`, `scripts/session_oracle.py` |
| 10 | Export: queue, conflicts, cancel, encoder retry, muxing, publishing | L | **Done** on macOS (E34 increment 6): `scripts/export_oracle.py`, `scripts/motion_oracle.py` |
| 11 | Preparation: queue, worker, progress, cancel, artwork, stem evidence, structure, voice separation | XL | **Done** on macOS (E34 increment 7), without drums and bass separation: `scripts/preparation_oracle.py`, `music_oracle.py`, `artwork_oracle.py`, `words_oracle.py`, `separation_oracle.py`, `native_only_check.py --song` |
| 12 | Turn every remaining Python fallback into a reported failure, remove `Resources/Backend`, test on a clean account | M | **Done** on macOS (E34 increment 8), also in a real new account: `scripts/native_only_check.py --clean`, `scripts/model_addresses.py`, `scripts/older_projects.py` |

Steps 3–10 let a prepared project reopen, be edited, saved and exported without Python. The proof on the
packaged app is `scripts/native_only_check.py --project`. Step 11 makes new songs work, proved with `--song`.

## The backend interface

- `StudioClient` (`ProtokeCore/StudioBackend.swift`) is what the window calls. It asks the native backend
  first. A Python service exists only for a developer who names a checkout in `PROTOKE_BACKEND`.
- To move an operation: add it to `NativeBackend.handles` and `answer`, add its cases to
  `scripts/studio_oracle.py`, and remove it from the unavailable list in `scripts/native_only_check.py`.
- Without `PROTOKE_BACKEND` the app is native-only, and `PROTOKE_NATIVE_ONLY=1` forces it. An operation that is
  not native then fails with `StudioUnavailable(.notYetNative)`.
- The five outcomes: `performed[...] == .native`, `== .python`, `.notYetNative`, an absent part in the
  component or capability answers, and `StudioAPI.Failure`. A native failure is never retried in Python.
- `implementations.py` counts who did each part. New Python or FFmpeg work has to call it.
- `StudioCatalogue.swift` is generated from the Python modules by `scripts/studio_catalogue.py`.
- Other clients can run `protoke studio OPERATION [BODY.json|-]` (exit 3 means not native yet), or keep a
  session with `protoke studio --serve`: one JSON request per line, one answer per line.
- `SongQueue` (`ProtokeStudio`) owns the prepared songs of one queue. `NativeBackend` finds it by its job
  identity, so a song never moves between the two backends once it is open.
- A queue goes to the native backend when it can do as much for every song in it as the service would
  (`SongQueue.isComplete`). Without a service it always does, and says what it leaves out.

## What the Mac app does without Python

| Part | Decision | What the app does |
|---|---|---|
| Scenes made by the director before E26 | Ported | 33 planned looks identical to Python (`composition_parity.py --classic`) |
| MacWhisper as a chosen engine | Ported | Reads its library, never writes it. Tested with stand-ins, not with the real program |
| The built-in checks in Diagnostics | Ported | The same results as Python |
| Projects without a prepared document | Ported | Open through Prepare. Saved words, timing and looks are kept |
| faster-whisper as a chosen engine | Dropped | Says so and offers the others. Words it saved are still used |
| Demucs: drums and bass, and its quicker voice separation | Not available | Supplied stems work. A native route needs an ONNX model |
| A native tool that failed | No fallback to Python | The stage reports the failure, and the song stays usable |

Python stays in the repository as the service of the other clients and as the reference for the oracles.

**Next, E35.** The other clients, and the parts under "Not Python, but they break the same goal".

Limits of the native export: a proof clip on the portable renderer is not native, and the FFmpeg path does not
look for a hardware encoder. Neither affects a Mac. Working files go to the system's temporary folder.

## Native separation

`ProtokeSeparation` splits a song into voice and accompaniment with the MDX-Net model on the bundled ONNX Runtime
1.24.2. It depends on nothing else of Protoke's except the runtime binding and the Fourier transform, so Stem Forge can use it.

- Supplied stems come first. Without the model the full mix is used, and the song's Analysis list says so.
- The model (67 MB) is an optional download in `ModelStore`, pinned by size and SHA-256.
- The result is cached by the audio's content, the model and the runtime. A moved song is not separated again.
- **The model's publisher states no licence.** Protoke downloads it on request and never bundles it. Settle this before 2.0.
- It fixes a fault of the Python separator, which multiplied by the mix's peak once too often. In a song not mastered
  to full level that left music in the voice (a 0.62 peak left 0.38 of it).
- Not done: drums and bass. No ONNX export of Demucs is installed here. Its code is MIT, but check the terms of the weights.

## Contracts that must not change

- Field names, optionality and number types in `StudioState.swift`. One wrong type makes a song unreadable.
- Job and song states by name, including `prepareCancelled`, `failedPrepare` and `failedRender`. A stopped song returns to `ready`.
- Cancel sets the flag, stops the worker's process group, then the encoder, under the same lock as publishing.
- Export writes beside the destination and publishes only a complete file.
- A model file appears only after it is verified. Models are downloaded only from Set Up in Settings, never while preparing a song. The Python separators still download theirs.
- Snapshot keys and float text. A changed key replans a song and changes a look the user approved.
- `colour_seed` is random per preparation and is saved with the prepared song.
- A prepared song is refused or prepared again, never half read. The rules are in [prepared-song.md](../docs/prepared-song.md).
- Each song keeps its own look. The look on screen goes with every preview, export, save and song change (`app.apply_look`).
- The four timings stay apart, and hand timing is never moved.
- The HTTP service stays for the browser client.

## Not Python, but they break the same goal

- **FFmpeg, ffprobe and libass** come with the app when `PROTOKE_MEDIA_TOOLS` names a folder made by `scripts/media_tools.py`
  (94 MB, copied from Homebrew). Otherwise the app looks for Homebrew's. FFmpeg with x264 is GPL, so publishing
  such an app is a licence decision for the user. The licence texts of glib and leptonica are still missing.
- **eSpeak NG** comes from Homebrew. It is GPL and part of the pilot's qualification. Without it the phoneme pass and
  the pilot report `runtime-absent`, and word timing still works.
- A build without `PROTOKE_ONNX_LIBRARY` has no native inference, and one without `PROTOKE_MLX_SWIFT` has no native MLX. `scripts/release.py` refuses to finish such a build.
- `gateway-forge`'s `RangeTransfer.swift` is GPL-3.0 and cannot be copied into Protoke.
- A development Mac can pass a no-Python test falsely, through `.venv`, the Application Support environment, Homebrew or `/usr/bin/python3`. `native_only_check.py --clean` denies all of them, and the home folder and other disks too.
- Any rebuild of `protokepilot` breaks the pilot's qualification. A new signature needs `scripts/pilot_release.py`.
