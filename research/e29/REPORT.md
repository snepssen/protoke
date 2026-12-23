# E29 increment 1: visor completion, baseline freeze, native foundations

Branch `claude/protoke-e29`, from E28 `053044c`. Worktree `protoke-e29` beside the main checkout. Artefacts are in `Research/Protoke/runs/e29`. Everything is local: nothing pushed or published.

## Summary

1. **Curved visor finished.** The curved Matrix face now uses the same LED colour as the flat face. Its glow surrounds each lit LED without washing through it, and individual cells stay distinct.
2. **Visual baseline frozen.** 45 reference frames across nine compositions are recorded, and one command now detects any pixel change.
3. **E29 native foundations started.** A new Foundation-only Swift module, `ProtokeProject`, now does the following without Python:
   - reads, validates and opens saved projects;
   - discovers companion artwork, lyrics and vocal stems;
   - checks the E24 acoustic qualification;
   - runs helpers with deadlines and cancellation;
   - writes JSON byte-identically to Python.

   The Mac app's **Add Songs** and **Add Folder** use it, so they no longer call the service. A new `protoke` command line exposes the same functions as JSON for the other clients.

The resource spike and preview pacing were investigated in the E28 follow-up (`053044c`, `4a4c26f`). Neither needed more work: the findings are summarised below and tracked in `research/BACKLOG.md`.

## 1. Curved visor (`599af75`)

| Isolated For Posting LED, 1080p | Core | Edge | 4 px | 8 px | 12 px | 16 px | Gap between LEDs |
|---|---|---|---|---|---|---|---|
| Flat (libass glow) | 191 | 0.48 | 0.39 | 0.28 | 0.17 | 0.09 | 0.74 |
| Curved, E28 follow-up | 218 (31 % white mix) | 0.57 | 0.50 | 0.36 | 0.20 | 0.09 | 0.91 |
| **Curved, E29** | **193** | **0.47** | **0.41** | **0.30** | **0.17** | **0.07** | **0.72** |

(Edge to 16 px columns are fractions of the core. Core is the red channel, 0–255.)

What changed in `paintVisor`:
- The core is the face colour, as on the flat path. The 31 % white mix is gone.
- The halo is masked only under *lit* LEDs. My first version masked it under every cell and left dark squares around the face; rendering caught it before commit.
- Glow strength was refitted from 0.74 to 0.68.

What did not change: geometry, projection, occlusion, the LED grid and the glow switch. The glow is still measured in LED pitches on the surface, so it foreshortens with head turns (`runs/e29/glow/turning-visor-e29.png`). Visor uploads remain 0 bytes, and E27's Hybrid proof costs 1.34 ms GPU per frame.

Seen in the signed app, in E28's Hybrid For Posting project reopened: `screenshots/03-curved-glow-live.jpg`.

The glow is a separate shader fit, not a shared bloom pass. The flat face's glow comes from libass outlines, and the curved face is drawn in Metal, so the two cannot share one implementation. They share a measured target instead: `glow/core.py` and the profile comparison above. A shared bloom pass belongs with E32 (character performance) and the E35 wgpu port.

## 2. Resource spike and preview pacing (bounded, closed in E28 follow-up)

- **Memory.** Classified as unbounded cache growth, not a leak and not shader or geometry rebuilding. libass caches had no limit (about 190 MB per renderer), and freed pages stayed counted against the app. The fix caps the cache and asks the allocator to return freed pages. Playing with face edits now holds a 185–205 MB footprint (465–481 MB before), and preparation while paused takes 93 MB. Export peak is 128 MB, frame-identical to before.
- **Pacing.** Each stage was measured separately:
  - requested, encoded and presented frames are equal: 120/120 per 2 s at 60 Hz;
  - GPU time is 0.5 ms per frame for Artwork and 0.8 ms for curved, so the display is the limit;
  - the only dropped frames are a single 33–67 ms gap when a new recipe is installed during playback.

  E28's earlier low count came from the metric itself (the presented handler was registered too late), not from the app.
- Remaining items are in the backlog as P2 #1 and #2.

## 3. Visual baseline (`scripts/visual_baseline.py`)

`research/e29/visual-baseline.json` holds SHA-256 values for raw BGRA frames. Each case has five frames, at 0, 10 %, 50 %, 90 % and the last frame:

| Case | Protects |
|---|---|
| artwork-mom-two-line | Full-frame Maybe One More, protected title, two-line default |
| artwork-one-line, artwork-two-line | Line modes |
| protogen-matrix-curved | Curved Matrix on black, invisible visor, turning head |
| hybrid-curved | Deliberate Hybrid |
| director-electronic, director-elegant | Auto Director treatments |
| for-posting-flat, for-posting-curved | For Posting, asymmetric smile, flat and curved |

- Every frame rendered identically twice.
- Checked against the E28 renderer, only the three curved cases changed, which is this pass's intended visor change. Artwork, director and flat For Posting frames are bit-identical.
- `verify` re-renders all 45 frames in 5 s.

## 4. Native foundations (`2b1a561`, plus this commit)

**`ProtokeProject`** (Foundation only, no third-party packages, builds wherever Swift and Foundation do):

| Part | Replaces | Evidence |
|---|---|---|
| `ProjectManifest` read, location, inspect, open | `portable_project.read/location/inspect/open_track` | 62 manifests: 21 saved E11–E28 projects (all open), 41 corrupt or unusual. Results and messages match Python on every one. 29 are refused, with the same 8 messages |
| `TrackDiscovery` | `track_assets` and `app.studio_assets`/`scan_audio_folder` | 41 tracks, 3 folder scans and 13 Unicode stems match exactly. Coverage includes ß, ﬁ, Ⅻ, full-width and combining accents, track-number vocal stems, symlinked and hidden folders, and pasted-lyrics identity |
| `OrderedJSON` | `json.load`/`lyric_sync.write_json` | 147 sidecars written by Python round-trip byte for byte. Float spelling matches `repr` on 23 edge values |
| `AcousticQualification` | `acoustic_pilot._fresh_assets` | Read-only. It also says *why* a combination is not qualified. It never changes a model, threshold or seal |
| `HelperProcess` | `subprocess.run(..., timeout=180)` | Exit status, stderr tail, timeout, and cancellation in under 5 s |
| `Locations` | `platform_support.config_dir/cache_dir`, `diagnostics.session_directory` | The same folders on macOS, Linux and Windows |

**`protoke` CLI** (`project inspect|open`, `assets`, `scan`, `acoustic-status`) prints the studio's JSON shapes. On all 62 manifests, its `project open` output matched the oracle exactly. This is the stable interface for clients that cannot link Swift.

**macOS app.** Add Songs, Add Folder and dropped folders use `TrackDiscovery`. A song now carries its owning `project`, which the service already accepts, so referenced-project imports no longer depend on the service's in-memory table. Opening a project folder records Support's recovery path, as Python did.
- *Verified in the signed app:* I opened a copy of E28's Hybrid project. The native scan registered it, and preparation restored Hybrid, For Posting, Matrix, Curved, Upper and 62 % (`screenshots/01–03`).
- *Speed:* both paths take milliseconds (native CLI about 10 ms including process start; Python 0.2–4 ms in-process). The gain is independence from Python, not speed.

**Workspace rules** (`ProtokeCore/WorkspaceRules`). Edit costs (redraw, redirect or prepare), exact face-preset application and request coalescing were extracted from the app and tested. A Python test keeps the native key lists equal to `app.py`'s.

## 5. Tests and checks

| Check | Result |
|---|---|
| Swift | **51 passed**, 0 failed. E28 had 31; this pass adds 15 project and 5 workspace tests. Parity tests run when `PROTOKE_PROJECT_ORACLE` is set (`swift-tests.log`) |
| Python | **319 ran**, 1 skipped, 0 failures. E28 had 317; this pass adds 2 mirror tests (`python-tests.log`) |
| Visual baseline | 45/45 frames reproduce |
| Release audit | 22 private-path findings, all pre-existing. My two new scripts initially added 2 by defaulting to SSD paths; they now take the location from an environment variable |
| Qualified helper | `protokepilot` SHA-256 `fbf2e3aa00da2d9abc8ac55b7be00ba59f711df2c2469f9e12aa2a8cb17adcba` in the E29 app |
| Signature | `codesign --verify --deep --strict` passes. Local ad hoc signature, not notarised |
| Inputs | E28 `inputs.sha256` verifies when run from `runs/e28` |
| Not run | Rust portable renderer test (`portable/` unchanged). The Linux and Windows builds |

**One test bug found and fixed:** my first coalescer test deadlocked. Its follow-up re-ran the same blocking closure, and the app's behaviour was correct.

## 6. Remaining native dependencies

All of these still run in Python during ordinary use:
- preparation orchestration, ASR and separation;
- lyric reconciliation and presentation, and the recipe builder;
- director, music structure and automation;
- character performance compilation and artwork analysis;
- project **saving** and relinking, face preset storage, the usage log and the diagnostics bundle;
- export orchestration.

FFmpeg still decodes, muxes and provides the Compatibility renderer, deliberately. Details are in `research/ROADMAP.md`.

## 7. Outstanding issues

`research/BACKLOG.md` holds the full list. In summary:
- **P0:** none open.
- **P1:** Python remains required (roadmap). Full-song look edits take 1.5–3 s. Project saving is not yet native. Linux and Windows are behind and unbuilt. There is no curved wgpu. The 22 private paths and notarisation remain.
- **P2:** the recipe-swap frame gap, memory headroom, Hybrid auto-placement on busy covers, unexercised preview controls, and no UI test target.

## 8. Next concrete tasks

1. **Native project save and relink** (`portable_project.create`, `relink`). Extend `project_oracle.py` to save each fixture with Python and with Swift, and compare bytes. Then switch the Mac's Save Project to the native path.
2. **Face presets, usage log and diagnostics bundle natively.** Include the For Posting catalogue identity test and redaction tests.
3. **Linux discovery.** Switch `LinuxStudio.addSongs` and `addFolder` to `ProtokeProject`, which compiles there unchanged. A GTK build is needed to verify it.
4. **Start E30.** Port the lyric presentation units and recipe builder behind a recipe-parity oracle, targeting full-song look edits under 250 ms.
