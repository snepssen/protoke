# E34 handover

Branch `claude/protoke-e30`. Outputs are in `$R/e34`, where `R` is the runs folder of the Protoke
research directory. Build as in the E33 handover.

Compare voice measurement with Python (seconds without audio):

    python scripts/voice_oracle.py --tool macos/dist/Protoke.app/Contents/MacOS/protoke --out OUT.json [--audio FILE...] [--timelines FILE...] [--structures FILE...] [--features FILE...]

- `ProtokeNumerics` holds the Python-order arithmetic shared by the voice and character code.
- `native_voice.py` is the bridge. Each function returns None to hand over to Python.
- `$R/e34/voice_timing.py` times Python against native on one song.
- `$R/e34/app/E34 Look` is the test project with its own look, and its export.

Build with speech recognition on MLX (macOS, Xcode's Metal toolchain):

    PROTOKE_MLX_SWIFT=CHECKOUT PROTOKE_ONNX_LIBRARY="$LIB" PROTOKE_SWIFT_SCRATCH=$R/e34-build PROTOKE_QUALIFIED_PILOT=$R/e28/qualified/protokepilot ./macos/build.sh

- `CHECKOUT` is MLX Swift 0.32.3 with `swift-numerics` beside it. A copy is in the `deps` folder of the
  Protoke research directory. `PROTOKE_MLX_SWIFT=1` downloads it instead.
- Use a scratch folder of its own (`$R/e34-build`): the package has other targets with MLX.

Compare the recogniser with Python, then its numbers on one section:

    python scripts/mlx_oracle.py record --out $R/e34/mlx SONG...
    python scripts/mlx_oracle.py compare --tool macos/dist/Protoke.app/Contents/MacOS/protokehear --out $R/e34/mlx
    PROTOKE_MLX_MODEL=SNAPSHOT PROTOKE_MLX_SECTION=$R/e34/mlx-section swift test --package-path macos --scratch-path $R/e34-test --filter ProtokeMLXTests

- `transcribe/__init__.py` decides the order (`ordered`, `candidates`) and which saved words still count
  (`earlier_identities`). `app.recognise_song` applies it.
- A new MLX Swift release means: change the commit in `build.sh`, `runtimeVersion` in `ParakeetMLX.swift`,
  `Package.swift` and the notices, then run both comparisons.

The model store:

    protoke models list
    protoke models status|verify|remove [--root DIR] ID...
    protoke models install [--root DIR] [--attached] ID
    python scripts/model_store_check.py macos/dist/Protoke.app/Contents/MacOS/protoke --work DIR [--speech]

- Always give `--root` when testing. Without it the commands act on the real models.
- The check needs the models installed, uses no internet, and leaves its copies in `DIR`.
- Pins are in `ModelCatalogue.swift` and, for the Python side, in `transcribe/hub.py`, `ipa_model.py` and
  `acoustic_performance.py`. `tests/test_model_store.py` compares them when `PROTOKE_DIRECTOR_CLI` is set.
- `checked.json` in the models folder records checksums by path, size and date. It can be deleted.
- `platform_support.hub_cache()` decides where the shared cache is, and tells the tool.
- Tests of Python download paths must switch the store off (`model_store.available`), or they reach the real models.

The native backend (macOS):

    "$PY" scripts/studio_oracle.py macos/dist/Protoke.app --work DIR [--config CONFIG] --output OUT.json
    python3 scripts/native_only_check.py macos/dist/Protoke.app --work DIR [--config CONFIG] --output OUT.json
    macos/dist/Protoke.app/Contents/MacOS/protoke studio api/defaults

- `CONFIG` is the settings folder. Both scripts copy from it and never write to it. `$PY` needs NumPy.
- The app has no way to start Python unless `PROTOKE_BACKEND` names a checkout. `PROTOKE_NATIVE_ONLY=1` overrides that.
- `PROTOKE_CI_OPENED=FILE` makes the app write who answered what once its window is open.
- After changing defaults, engines or components in Python, run `scripts/studio_catalogue.py`.
- `$R/e34/pytests.sh` runs the Python tests in four processes.

A Mac release, and the helper after another signature:

    PROTOKE_MLX_SWIFT=CHECKOUT PROTOKE_ONNX_LIBRARY="$LIB" PROTOKE_QUALIFIED_PILOT=$R/e28/qualified/protokepilot python3 scripts/release.py build macos-arm64 OUT
    PROTOKE_RESEARCH=RESEARCH "$PY" scripts/pilot_release.py SIGNED.app --qualified $R/e28/qualified/protokepilot --work DIR --models DIR

- With `PROTOKE_CODESIGN_IDENTITY`, also set `PROTOKE_PILOT_QUALIFICATION` to an empty private folder. It will hold
  private audio and weights, so never put it beside the archive.
- The new `qualification.json` belongs with the models of the Mac that runs that release.

Project saving:

    PROTOKE_RESEARCH=RESEARCH "$PY" scripts/project_save_oracle.py --tool macos/dist/Protoke.app/Contents/MacOS/protoke --work EMPTY_DIR [--count N] [--seed N]
    protoke project create REQUEST.json|-
    protoke project relink MANIFEST ASSET FILE

- `portable_project.create_here` is the Python reference. `native_project.py` is the bridge and shows the request.
- Create files whose name comes from a song with `ExactFiles` or `writeAtomically(_:toPath:)`, not with Foundation.

Prepared songs without Python (macOS). `P` is a saved project, `APP` the app, `TOOL` its `protoke`:

    "$PY" scripts/prepared_song_oracle.py --app APP --home PRIVATE_HOME --work EMPTY_DIR SONG... --settings plain director pilot
    "$PY" scripts/song_oracle.py --tool TOOL [--made-up N] FOLDER...
    "$PY" scripts/composition_parity.py --tool TOOL --app APP [--looks N] FOLDER...
    "$PY" scripts/session_oracle.py --app APP --tool TOOL --work EMPTY_DIR [--edits N] P...
    "$PY" scripts/export_oracle.py --app APP --tool TOOL --work EMPTY_DIR [--only CASES] P...
    "$PY" scripts/motion_oracle.py --tool TOOL
    python3 scripts/native_only_check.py APP --work DIR --project P [--project P...] [--renderers native compatibility]

- The first makes saved projects with a prepared song, which the others read. They copy what they are given.
- The last is the acceptance test: open, edit, save, reopen and export with Python forbidden and no models.
  Give project folders without a slash at the end.
- The session and export oracles start the native side with Python forbidden, and fail if a Python process appears.
- Use a release build of the tool. A debug build is many times slower.
- `protoke studio --serve` keeps a session: one `{"path": …, "body": …}` per line, one answer per line.
  `protoke song` answers single questions about a `Song.json` and is meant for the oracles.
- `$R/e34/prepared` has the saved projects, `$R/e34/{session,export,workflow}-check.sh` run the checks in parallel.
- Run the ordinary app without Python: `open -n --env PROTOKE_NATIVE_ONLY=1 -a APP PROJECT_SONG`.

Where things are: `ProtokeProject/PreparedSong.swift` (the format), `ProtokeStudio` (`SongQueue` owns the songs,
`SongRequests` answers, `Look`, `LyricLayout` and `Composer` make a composition, `SongExport` and `Compatibility`
export), `ProtokeProject/ProjectRelink.swift` and `ProtokeMac/RelinkView.swift` (moved files).

New songs without Python (macOS). `MODELS` is the managed `models` folder, `STEM` a real vocal stem:

    "$PY" scripts/preparation_oracle.py SONG --app APP --work EMPTY_DIR [--cases NAME...] [--cache FOLDER]
    "$PY" scripts/separation_oracle.py --tool TOOL --library "$LIB" --models MODELS --work DIR SONG[=STEM]...
    "$PY" scripts/music_oracle.py --tool TOOL --work DIR SONG[+vocals=FILE...]...
    "$PY" scripts/artwork_oracle.py --tool TOOL --work DIR [--finder PROTOKEALIGN] PICTURE...
    "$PY" scripts/words_oracle.py --tool TOOL [--reports FOLDER...] [--made N]
    python3 scripts/native_only_check.py APP --work DIR --song SONG [--song SONG...]

- The last is the acceptance test for new songs. It uses the installed models and forbids Python.
- The `separated` and `two-stem` cases of the preparation oracle always differ: native separation fixes a fault.
- Prepare at most two songs at once on 16 GB. The music model takes about 4 GB.
- `SongPreparer` prepares one song, `AnalysisPasses` runs the helpers, `SongQueue.isComplete` decides who gets a queue.
- `$R/e34/{prep,music,artwork,packaged}-check*.sh` run the checks in parallel.

The app without Python (macOS), and the clean environment:

    python3 scripts/media_tools.py EMPTY_FOLDER
    PROTOKE_MEDIA_TOOLS=FOLDER (with the build variables above) ./macos/build.sh
    python3 scripts/native_only_check.py APP --work DIR --clean [--config CONFIG] [--song SONG] [--project P] [--batch P --batch P] --output OUT.json
    "$PY" scripts/older_projects.py APP --work DIR --output OUT.json PROJECT...
    "$PY" scripts/composition_parity.py --tool TOOL --app APP --classic FOLDER...

- `--clean` runs the app in a sandbox without any Python, Homebrew, developer tools, checkout or home folder. It links the
  installed models, so it does not test downloads.
- `packaged_health.py` drives the native backend of the app. The oracles start the Python service of this checkout.
- `PROTOKE_BACKEND=CHECKOUT` gives a development app a Python service. Nothing else does.
- Run `export_oracle.py` cases with a failing renderer with a separate release `protoke`, not the one in the app.
- `ProtokeStudio/BuiltInChecks.swift` and `MacWhisper.swift` are the parts ported last.

Before a release, ask the servers whether every pinned model file is still there (headers only):

    python3 scripts/model_addresses.py macos/dist/Protoke.app/Contents/MacOS/protoke

- A file that moved gets another commit in `from:` (`ModelCatalogue.swift`) and in `SOURCES` (`ipa_model.py`, `transcribe/hub.py`).
  The model's own `revision` stays, because folders, caches and saved results are named by it.

Next: E35. See `research/BACKLOG.md` for the open P1 items. See `research/BACKLOG.md` for the open P1 items.
