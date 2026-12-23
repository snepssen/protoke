# E29 handover

The persistent plan is in `research/ROADMAP.md` and the issue list in `research/BACKLOG.md`; update both after each increment. This file covers how to build, verify and continue.

## State

- **Branch:** `claude/protoke-e29`. Worktree: `protoke-e29`, beside the main checkout.
- **Commits:** `599af75` (curved visor), `2b1a561` (native foundations and baselines), and the app-integration commit after them.
- **Artefacts:** `$R/e29`, where `$R` is the `Research/Protoke/runs` folder on the development SSD. These include the glow evidence, baseline frames, the project oracle and its fixtures, screenshots, logs, `benchmarks.json`, `outputs.sha256` and `Protoke-E29-arm64.zip`.
- **Build scratch:** `runs/e29-build`. `build.sh` uses SwiftPM's native build system, so products are in `runs/e29-build/out/Products/Release/`.

## Build and verify

```sh
R=/path/to/Research/Protoke/runs   # the runs folder on the development SSD
# Signed app with the qualified helper
PROTOKE_SWIFT_SCRATCH=$R/e29-build PROTOKE_QUALIFIED_PILOT=$R/e28/qualified/protokepilot \
  CLANG_MODULE_CACHE_PATH=$R/e29-build/clang-cache ./macos/build.sh
shasum -a 256 macos/dist/Protoke.app/Contents/MacOS/protokepilot   # must be fbf2e3aa…cba

# Swift tests (the parity suite needs the oracle)
PROTOKE_PROJECT_ORACLE=$R/e29/project-oracle/oracle.json \
  swift test --package-path macos --scratch-path $R/e29-build

# Regenerate the oracle (rebuilds the fixtures under the output folder)
PROTOKE_RESEARCH="$R/.." \
  "$HOME/Library/Application Support/protoke/python/bin/python" scripts/project_oracle.py --out $R/e29/project-oracle

# Visual baseline (renderer: a release protokerender)
PROTOKE_RUNS=$R python3 scripts/visual_baseline.py verify \
  --render $R/e29-build/release/protokerender --manifest research/e29/visual-baseline.json --png /tmp/changed

# Python tests and release audit
"$HOME/Library/Application Support/protoke/python/bin/python" -m unittest discover -s tests
"$HOME/Library/Application Support/protoke/python/bin/python" scripts/check_release.py   # 22 known findings
```

A quick renderer build: `swift build --package-path macos --scratch-path $R/e29-build -c release --product protokerender` (about 5 s incremental). The first debug `swift test` builds every module and takes over 10 minutes.

## Rules to keep

- **Visual changes.** If a change is meant to alter frames, run `visual_baseline.py verify` first and confirm that only the intended cases changed. Then `freeze` again and commit the manifest with the change.
- **Native ports.** A native port is accepted only on parity with its Python oracle. Extend `scripts/project_oracle.py` (or a sibling oracle) before porting, not after.
- **New files.** Must not contain private absolute paths: take locations from an environment variable or an argument (`check_release.py`).
- **Never modified:** `protokepilot`, models, thresholds, seals, the For Posting preset, and source media. `AcousticQualification` only reads.
- **In-app tests on a saved project:** test on a copy (`runs/e29/projects/E29 Reopen Hybrid` is one). Preparing writes sidecars beside the audio.

## Where things are

| Need | Look at |
|---|---|
| Curved glow constants | `macos/Sources/ProtokeMetal/VisorShader.swift` (`GLOW_STRENGTH`, `GLOW_FALLOFF`). Measurement: `runs/e29/glow/core.py`, `frames.sh` |
| Project, discovery and qualification code | `macos/Sources/ProtokeProject/` |
| CLI | `macos/Sources/protoke/main.swift` |
| Workspace rules and coalescing | `macos/Sources/ProtokeCore/WorkspaceRules.swift`. Mirrored in `tests/test_workspace_e28.py` |
| Mac discovery integration | `StudioModel.addSongs`/`addFolder`, `Song.project` |

## Not done or not verified

- Project **saving** is still Python. That is the next task.
- The `protoke` CLI is not copied into the app bundle yet.
- In the app, only the project-folder path was exercised. Adding a single loose song in the app was not; it is covered by the parity tests on the same function.
- Linux GTK still calls `api/assets` and `api/expand`. Neither Linux nor Windows was built.
- The Rust portable test was not re-run (`portable/` unchanged).
- Unicode folding parity has only been tested with macOS Foundation.
