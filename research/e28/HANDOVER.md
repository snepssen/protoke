# E28 handover

## Where things are

- Branch: `claude/protoke-e28` (worktree `protoke-e28` beside the main checkout). Its parent is `codex/protoke-e27` at `3bff267`. Frozen references are unchanged: E26 is `baseline/protoke-e26` (`c86f311`) and E25 is `a1528f1`.
- Research output: `$RESEARCH/runs/e28`, where `$RESEARCH` is the Protoke research root on the external SSD:
  - `REPORT` material: `benchmarks.json`, `*-tests.log`, `release-audit.log`, `build-*.log`, `app-signature.txt`
  - `screenshots/before` (E27) and `screenshots/after` (E28). `screenshots.sha256`
  - `renders/`: the pilot Hybrid curved one-line export, the *Maybe One More* Artwork two-line export and the *Maybe One More* Protogen For Posting curved export
  - `full/`: E28 vs E27 `protokerender` on the E27 full-song recipe. `visor/`: the curved visor upload check
  - `frames/`: stills taken from the exports. `projects/`: the saved portable project
  - `inputs/` and `inputs.sha256` (copies only). `outputs.sha256`
  - `Protoke-E28-arm64.zip`: the signed app (ad-hoc signature, local use only)
  - `user-data-backup/`: `face-presets.json` and `render-usage.sqlite3` as they were before E28
  - `qualified/protokepilot`: the E24 helper used for every build
- Build scratch: `$RESEARCH/runs/e28-build`

## Build

```bash
cd protoke-e28
R="$RESEARCH/runs"
PROTOKE_SWIFT_SCRATCH="$R/e28-build" \
PROTOKE_QUALIFIED_PILOT="$R/e28/qualified/protokepilot" \
CLANG_MODULE_CACHE_PATH="$R/e28-build/clang-cache" \
./macos/build.sh
codesign --verify --deep --strict macos/dist/Protoke.app
shasum -a 256 macos/dist/Protoke.app/Contents/MacOS/protokepilot   # must be fbf2e3aa…cba
```

## Verify

```bash
PY="$HOME/Library/Application Support/protoke/python/bin/python"
"$PY" -m unittest discover -s tests                     # 317 run, 1 skip
swift test --package-path macos --scratch-path "$R/e28-build" --configuration release   # 31 pass
E="$R/e11"; RUSTUP_HOME="$E/rustup" CARGO_HOME="$E/cargo" \
  PATH="$E/rustup/toolchains/1.91.1-aarch64-apple-darwin/bin:$PATH" \
  cargo test --manifest-path portable/Cargo.toml --offline   # 1 pass
"$PY" scripts/check_release.py                          # 22 pre-existing private-path findings
"$R/e28-build/release/protokerender" "$R/e27/full/composition.json" \
  --output /tmp/mom.mp4 --metrics /tmp/mom-metal.json --bitrate 12000000   # ≈74 s on M1
```

Preview measurement: launch with `open -n --env PROTOKE_PREVIEW_METRICS_FILE=<csv> -a macos/dist/Protoke.app <audio>`. Frame windows go to `<csv>`. Recipe, direction and regenerate latencies go to `<csv>.requests.csv`.

## How the workspace is built

Read `WORKSPACE.md` first. In short:
- `Workspace.swift` holds the window, the toolbar (workspace picker, `ActivityIndicator`, primary action, gear menu) and the split layout.
- `NativeRenderPreview.swift` holds `PreviewStage`, `TransportBar` and `MetalSurface`, which handles on-demand drawing, occlusion and suspension, and the metrics.
- `WorkspaceModel.swift` holds the live edit contract (`liveLookKeys` ↔ `LIVE_LOOK_KEYS` in `app.py`) and the coalescing preview requests. Only the debounce is cancellable. Never make a recipe request a child of a cancellable task again: that was the "cancelled" stale-preview bug.
- Inspectors: `MediaInspector` (`FilesView.swift`), `SyncView(part: .inspector)`, `StudioInspector` (`LookView.swift`) and `ExportInspector`.

If you add a presentation setting, add it to both key lists, and add a type default in `DEFAULTS` so that `live_value` can check it. Analysis settings must not be added.

## Open items, in suggested order

1. **Settled since the first handover:**
   - Displayed pacing is 60 fps on screen. Keep `PreviewMetrics.observe` before the present, or the presented count reads low.
   - Curved glow matches the flat face (`GLOW_STRENGTH`/`GLOW_FALLOFF` in `VisorShader.swift`; refit with `glow/fit.sh`).
   - Preview memory is bounded by the libass cache cap (`PT_ASS_BITMAP_CACHE_MB`, 32) and the post-swap allocator relief in `RenderProof`.

   Still open: the curved LED core is paler than the flat one (31 % white mix in `paintVisor`), a deliberate E27 look that was left alone.
2. **Full-song look edit latency** (about 1.5 s, up to 3 s with a curved face). Roadmap stage 2 (native recipe builder) fixes the root cause. Until then, a smaller step is to cache the face/visor track when only typography changes.
3. **`protokealign recognise` exits non-zero** on these inputs ("acoustic analysis could not finish", pre-existing in E27). Investigate in an acoustic pass, not in UI work.
4. A UI test target for ProtokeMac (preview coalescing, key-list parity with Python).
5. Linux GTK and Windows WPF clients: port the workspace layout. They share the service contract.
6. E29: the roadmap in `MIGRATION_ROADMAP.md`.

## Preserved and not touched

The E24 helper, models, thresholds and publication policy. The visor geometry and shell default. `face-presets.json` (SHA-256 `279f5af1…`, same before and after). The original fixtures, annotations, renders and model installations. FFmpeg.
