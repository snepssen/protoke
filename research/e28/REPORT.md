# E28: workspace redesign, permanent preview, workflow consolidation and native dependency audit

Branch `claude/protoke-e28`, created from `codex/protoke-e27` at `3bff267`. Research artefacts are in `$RESEARCH/runs/e28` (`$RESEARCH` is the Protoke research root on the external SSD). Everything is local and nothing was pushed.

## Summary

The macOS app now has a single window built around a permanent native composition preview. The toolbar holds a four-workspace switcher (**Media · Sync · Studio · Export**), one status indicator and one primary action. Each workspace has an inspector on the right. Look, direction and character edits after preparation update the live Metal preview in place, including during playback. They do not run recognition, separation or acoustic analysis again. The validated backend was left alone: the E24 helper digest, the thresholds, the models, the visor geometry and the For Posting preset are unchanged.

| | E27 | E28 |
|---|---|---|
| Navigation | Header bar, left step sidebar, bottom step footer | Toolbar segmented control (⌘1–4) |
| Composition preview | Modal *Render Preview* sheet, plus a separate mock preview in Sync | One permanent Metal preview in every workspace |
| Status and progress | Footer spinner, in-page progress card, sidebar song count | One toolbar indicator with Stop and a detail popover |
| Editing the look after preparation | Locked. *Edit Look…* discarded the prepared job | Live, from cached evidence |
| Renderer choice | Settings sheet | Export inspector |
| Acoustic pilot toggle | Footer | Media inspector, under Analysis |

Before/after screenshots are in `runs/e28/screenshots/{before,after}`.

## 1. UI audit (E27, running app)

The E27 audit was done in the signed E27 app before any change (`screenshots/before/01–11`).

- **Navigation.** There were three parallel navigators: a header (logo, Stats, Settings), a left sidebar (Files / Look / Sync / Review & Export with the song count) and a footer (step dots and contextual buttons). They all showed the same position in the workflow.
- **Status duplication.** Recognition progress appeared in a content card and again as a footer spinner with Stop. Analysis state appeared in the Sync header and again in the footer.
- **Previews.** There were two preview paths. Sync had its own mock "Live timing preview". The real *Composition Preview* was a modal sheet, and it shrank when its Composition disclosure opened (`before/08–09`). The ordinary workflow required opening and closing that sheet repeatedly.
- **Look after preparation.** The look was locked after preparation (`before/11`). Changing a font meant *Edit Look…*, which discarded the prepared job and prepared again.
- **Scattered settings.** The renderer was chosen in the Settings sheet, the acoustic pilot in the footer and Face per song in the queue. The Sync page had a duplicate song-position slider.
- **Shared framework.** There is no shared Swift package. The family convention covers native SwiftUI toolbars, segmented principal pickers (Stem Forge), `HSplitView` work areas (Voice Forge `Workbench.swift`), dynamic light/dark `NSColor` themes (Voice Forge `Theme.swift`, Gateway Forge `Shell/Theme.swift`), and a five-state status dot (Gateway Forge). E28 follows these conventions inside ProtokeMac. It adds no runtime and does not restructure the other projects.

## 2. What changed

Code changes: `Workspace.swift` (window, toolbar and status indicator), `WorkspaceModel.swift` (preview lifecycle and live edit contract), `NativeRenderPreview.swift` (permanent stage, transport and resource-aware Metal surface), `ExportInspector.swift`, and reworked `FilesView.swift`, `SyncView.swift`, `LookView.swift`, `ReviewView.swift`, `StudioModel.swift` and `ProtokeApp.swift`. `CompositionControls.swift` (unused) was removed. In `app.py`, `LIVE_LOOK_KEYS` and `live_value` let `api/studio/gpu-preview` apply presentation edits to a prepared song. `tests/test_workspace_e28.py` was added. The design is in `WORKSPACE.md` and the user workflow in `WORKFLOW.md`.

Fixes found during verification in the real app:
- **Startup.** The service launch ran in the window's `.task`. An open-file event (opening a song or project from Finder) cancelled that task, and the window showed "Couldn't open the render service … CancellationError". The launch now runs in its own task. Verified by launching with a project folder.
- **Stale preview on overlapping edits.** Changing the composition while a recipe request was in flight cancelled that request. The queued follow-up was dropped, and the preview stayed on the old composition with "cancelled" (`after/bug-preview-cancelled-before-fix.jpg`). Now only the debounce wait is cancellable. Requests always finish and coalesce. Verified by changing the composition, preset, style and visor in quick succession: all six requests completed and the preview settled on the final state (`after/21`).
- **Layout.** Inspector tabs clipped when *Look* was selected (AppKit sizes every segment to the widest label), so the tabs now use the small control size. The artwork buttons truncated, so they are now a labelled row. The Media queue pane and the Sync and Export lower panes now have height caps, so the preview keeps most of the window.

## 3. Workflow verification (signed app, M1 MacBook Pro)

| Step | Result |
|---|---|
| Import audio | ✓ Open-file events for the pilot clip, *Maybe One More* and a project folder (copies in `runs/e28/inputs`). Drag and drop was not exercised |
| Lyrics and artwork | ✓ Found automatically beside the audio (`.md`, `.png`). The vocal stem was found for the pilot |
| Stems / separation | ✓ The pilot reused its stem. *Maybe One More* ran with separation off (optional) |
| Recognise / reuse timing | ✓ Existing timed words were reused, and the words are byte-identical after preparation and in the saved project (`0af96572…`) |
| Qualified experimental acoustic pilot | ✓ *Maybe One More* (48 kHz mix): "Experimental pilot · 3,829 acoustic occurrences · fresh sound-group timing". The separate `protokealign recognise` phonetic pass reports "acoustic analysis could not finish". This also happened in E27 (`before/08`), and E28 does not change it |
| Review timings | ✓ Sync opened with the timeline under the preview. No corrections were needed or made |
| Studio: composition mode | ✓ Artwork, Protogen and Hybrid, switched live during playback |
| Lyric appearance | ✓ Two lines → one line, live during playback (`after/03–04`) |
| Director controls | ✓ Auto Director, profile and axes. **Regenerate** produced new seeds and the status stayed *Prepared* |
| Play, pause, seek, scrub | ✓ Play and pause with the transport button. The slider seeks while paused. The Space shortcut and scrubbing during playback were not exercised |
| Speed control, full-screen preview | **Not exercised** in this pass (controls present, ⌃⌘F wired) |
| Character settings | ✓ For posting, Matrix, Flat → Curved, Hybrid side. `face-presets.json` SHA-256 unchanged (`279f5af1…`). The saved project's dials equal the preset exactly |
| Save portable project | ✓ `runs/e28/projects/E28 Pilot Hybrid` |
| Reopen | ✓ Hybrid, one line, Matrix, Curved, For posting and the director seed were restored. Nothing was regenerated |
| Export | ✓ Pilot Hybrid (7 s) and *Maybe One More* Artwork and Protogen (full songs) |
| Cancel and restart export | ✓ Toolbar Stop → *Stopped*, **Resume 1 Unfinished** → completed |
| Light and dark appearance | ✓ `after/16–18` (light), the rest dark |
| Window sizes | 1280×800 (default) and 1440×869 (display maximum). Smaller laptop widths down to the 980×620 minimum were not screenshotted |

## 4. Visual regression check

All in the permanent preview, with the matching exported frames in `runs/e28/frames`:
- *Maybe One More*, **Artwork**: full-canvas art, title protected, two lines over the art, no character inserted, no text patch (`after/16, 20`, `frames/mom-app-65.9.jpg`).
- **For Posting Matrix on black** (Protogen, Auto Director off): pure black, no visible sphere, oval or mask. The resting crooked smile has the character's left corner raised, with no generic intermediate pose between singing and silence in the sampled frames (`after/21`, `frames/mom-protogen-montage.jpg`).
- **Curved Matrix** visor: zero per-frame visor uploads (`visorUploadsBytes 0`, geometry 14,076 B, identical to E27 on the same recipe).
- **One line and two lines**: both verified live and in export.
- **Hybrid**: deliberately selected. The art stays full-frame and the face is placed by E27's text and saliency logic. On this dense cover the automatic side overlaps the word "More". E27 documented the same limitation, and the Side and Position controls are the remedy.

## 5. Measurements (`runs/e28/benchmarks.json`)

| Measure | Result |
|---|---|
| Cold preview (first recipe) | Pilot 7 s: 0.42 s service + 1.20 s install. *Maybe One More*: 0.16 s + 0.04 s |
| Warm look edit | Pilot: 0.012–0.021 s. *Maybe One More* (243 s): **≈1.45 s**, all of it Python recipe rebuild. Curved Protogen 1.1–3.0 s. There is a 220 ms debounce |
| Regenerate | Director plan 0.04–0.05 s, then recipe ≈1.4 s, so ≈1.5 s to an updated preview on the full song. No analysis runs |
| Compositor throughput while playing | 116–121 frames drawn per 2 s (1920×1080 drawable). About 2.1 ms CPU encode and 1.2 ms GPU per frame |
| **Displayed** pacing | **60 fps on screen.** Protoke frontmost on the 60 Hz built-in display, no overlay, *Maybe One More* playing: 120 of 120 drawn frames presented per 2 s, every interval 16.67 ms (p95 and max 16.67 ms) in both Artwork and curved For Posting Matrix (`metrics/pacing-final.csv`). A composition change applied during playback causes isolated 33–67 ms gaps while the new recipe installs. Earlier E28 readings of about 50 of 120 were wrong: the metric attached presented-handlers after the present had been queued, which Metal does not count. With the handlers attached first, the original command-buffer present and a direct present both measure 120 of 120 (`pacing-command.csv`, `pacing-immediate.csv`). No rendering code changed. E27 never measured presented frames |
| Paused | No draws, 1.2 % process CPU |
| Covered or minimised | 66 frames drawn over 65 s while covered by another app (the display link stops) |
| During preparation or export | Surface suspended |
| Preview process memory | Footprint (whole ProtokeMac process) 93 MB prepared and paused in Artwork, 185–205 MB while playing with face changes made during playback (`metrics/memory-stages.txt`). Before the fix in §7, the same sequence reached 465–481 MB and stayed there (`memory-stages-before.txt`) |
| Native export, same recipe, same session | E28 `protokerender` **74.04 s** vs E27 binary 75.59 s. Max RSS 117 MiB vs 126 MiB. After the libass cache cap (§7): 74.18 s, max RSS 96 MiB, peak footprint 128 MB (was 158 MB), frame-identical output. E27's report said 83.61 s under its own conditions. 14,603 frames, 14,603 unique PTS |
| App export, full song (recipe + Metal + mux) | ≈85 s wall-clock for Artwork and for Protogen curved. Audio − video end = −0.375 ms (same as E27) |

## 6. Tests and audits

- Python: 317 tests (E27's 314 + 3 new), 1 skip, 0 failures (`python-tests.log`).
- Swift: 31 passed, 0 failed (`swift-tests.log`). The ProtokeMac target has no test target. The UI fixes were verified in the app.
- Rust: portable renderer test 1/1 (`rust-tests.log`, using the SSD toolchain in `runs/e11/rustup`).
- Release audit: the same 22 private-path findings as E27. None are new (`release-audit.log`).
- Qualified helper: `protokepilot` SHA-256 `fbf2e3aa00da2d9abc8ac55b7be00ba59f711df2c2469f9e12aa2a8cb17adcba` in all four E28 builds.
- Inputs: `inputs.sha256` verified after all runs. The originals in the E23 fixture and the renders were never written.

## 7. Curved-face glow and preview memory (follow-up)

**Glow.** The curved Matrix face had almost no glow. The flat face's glow comes from a libass outline (6–9 px border in the face colour, blurred 6–11 px). The curved shader only added a halo from the 3×3 neighbouring LEDs at weight 0.145. Measured through an isolated For Posting LED on black at 1080p:

| | Edge | 4 px | 8 px | 12 px | 16 px | Gap between LEDs | Halo energy |
|---|---|---|---|---|---|---|---|
| Flat | 0.57 | 0.46 | 0.33 | 0.20 | 0.10 | 0.87 | 4.17 M |
| Curved, before | 0.06 | 0 | 0 | 0 | 0 | ≈0.08 | 0.42 M |
| Curved, after | 0.57 | 0.50 | 0.36 | 0.20 | 0.09 | 0.91 | 4.78 M |

(Values are relative to core brightness.)

`paintVisor` now applies a Gaussian falloff from each lit LED's rounded edge within two cells, weighted by that LED's level. The contributions combine like a blurred union (`0.74·(1−e^−Σ)`, falloff 3.8 per pitch²) and the result is composited under the core. Nothing else changed:
- surface geometry, projection, occlusion and LED grid
- the glow switch (off still means no halo)
- per-frame uploads (still 0)

The halo is in LED-pitch units on the surface, so it foreshortens with the visor when the head turns (`glow/turning-visor-after*.png`). GPU cost on E27's curved Hybrid proof: 1.10 → 1.35 ms per frame. Evidence is in `glow/`, with the fitting script `glow/fit.sh`.

**Memory.** The figure earlier in this report was misattributed. The curved face is cheap (100–114 MB footprint while playing). The growth came from the flat Matrix face playing. Protoke never set libass cache limits, so every libass renderer grew towards the library defaults: about 128 MB of bitmaps plus 64 MB of composites. Those pages stayed counted against the process after the face was replaced: the live heap was 22 MB, but 393 MB of small allocations stayed dirty.

Two changes:
- `ProtokeASS` caps each renderer's bitmap cache at 32 MB with `ass_set_cache_limits`. A full-song flat Matrix render now peaks at 200 MB instead of 403 MB, in the same wall time (71.5 s), and all 14,580 decoded frames are identical.
- The preview asks the allocator to return freed pages (`malloc_zone_pressure_relief`) 2 s after a compositor is replaced.

The first version of the second change crashed. Its closure inherited main-actor isolation and Swift 6 trapped on the background queue (`memory/crash-relief-isolation.ips`). It now runs in a detached task, and the full sequence was re-run on that build without a crash. The two changes were measured together, not separately.

## 8. Python and native dependency audit

See `PYTHON_INVENTORY.md` (every production Python responsibility, with module, reason, native alternatives, licensing, complexity and the regression tests needed, plus FFmpeg's responsibilities listed separately) and `MIGRATION_ROADMAP.md` (staged plan). E28 completed no migration. The smallest candidates (helper launchers and project I/O) belong with the E29 parity harness, not with a UI pass.

## Answers

**1. Is the normal karaoke creation workflow easier?**
Yes. A song now goes through add → **Prepare** → Studio → **Export** in one window without modal sheets. Preparation reuses existing timing and stems. The look can be changed after preparation without discarding work. The preview is always visible, and Stop and progress are always in the same place.

**2. Which duplicated controls and indicators were removed?**
Removed: the header logo bar, the left step sidebar and its song count, the footer step dots and footer action buttons, the footer spinner and Stop (duplicating the progress card), the in-page recognition progress card, the Sync mock "Live timing preview", the duplicate Sync song-position slider, the modal Render Preview as the ordinary path (the FFmpeg proof clip remains as an explicit check), and page headings and batch log cards on Review. Moved: the renderer picker to Export, and the acoustic pilot toggle to Media. The toolbar `ActivityIndicator` is now the single authority for stage, jobs, progress, cancellation and readiness. Errors go to the single window alert, and per-job detail is in its popover.

**3. Can the user customise and regenerate the composition without leaving the permanent preview?**
Yes. Studio's Look, Direction, Character and Effects tabs update the same Metal preview in place, during playback, and Regenerate does the same. On a full four-minute song an update takes about 1.5 s (Python recipe rebuild). On short clips it is effectively instant.

**4. Are existing advanced capabilities still accessible?**
Yes. Modulation routes, stem selection and analysis options, effect parameters, the Face Editor (all dials), performance channels, artwork replacement and protection, manual lyric editing and timing review, phonetic review, director locks and details, renderer selection and diagnostics are all kept. They sit behind disclosures, tabs and the gear menu instead of the default view.

**5. Have E24–E27 acoustic and visual improvements survived?**
Yes, as far as this pass measured. The curved visor's geometry is unchanged; only its glow was brought in line with the flat face (§7). The qualified helper is byte-identical, and the pilot produced fresh sound-group timing on a qualified input. Word timings are unchanged. The export clock is identical (14,603 unique PTS, 0.375 ms). The visor makes zero per-frame uploads and its geometry is unchanged. Full-frame Artwork, the two-line default, the invisible curved projection and the exact For Posting dials and crooked smile all held. The pre-existing `protokealign recognise` failure message is unchanged from E27.

**6. Which production components still require Python?**
All orchestration (`app.py` runs in every session). Also ASR adapters, separation, model install, lyric reconciliation, recipe, director and automation building, character performance compilation, artwork and music analysis, and project serialisation. Native code does the rendering, encoding, preview drawing, the qualified pilot, music-lyrics alignment and eSpeak phonemisation. FFmpeg still decodes audio and muxes the native export.

**7. What is the safest migration order for Python-free production distribution?**
(1) Native helper launchers and project I/O. (2) Lyric presentation and the recipe builder. (3) Director and automation. (4) Character performance. (5) Artwork analysis. (6) Native audio decode and mux on macOS. (7) ASR on ONNX Runtime. (8) Stem separation (optional, licence-bound). (9) Orchestration. Each stage is gated on byte or tolerance parity with the Python output, and the qualified pilot is never touched (`MIGRATION_ROADMAP.md`).

**8. What outstanding problems remain before Protoke 2.0?**
- The curved LED cores are paler than the flat ones: E27's shader mixes 31 % white into each core. The glow now matches (§7), but the core tint was left alone.
- Full-song look edits take about 1.5–3 s until the recipe builder is native.
- The `protokealign recognise` phonetic pass fails on these inputs (pre-existing).
- Hybrid automatic placement on dense covers.
- Before preparation, the stage shows E27's labelled SwiftUI *layout sketch*, not compositor output. The real composition appears as soon as preparation finishes.
- Speed control and full-screen preview were not exercised.
- No UI test target for ProtokeMac.
- Linux GTK and Windows WPF clients were not updated to the new workspace. They still use the same service contract, and neither was built or run in E28.
- Curved wgpu and physical Windows/Linux GPU and encoder qualification.
- Python removal (roadmap stages 1–9).
- Model store and licences for separation.
- Notarisation: the build is ad-hoc signed for local use only.
- Broader multilingual qualification.
- The 22 pre-existing private-path audit findings in older research notes.
