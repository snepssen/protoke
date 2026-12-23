# E28 workspace architecture

## Window

```
┌ toolbar ─────────────────────────────────────────────────────────────────────────────┐
│ [+ Add ▾]  Song · Workspace   [ Media | Sync | Studio | Export ]  ◔ status  [Prepare|Export]  [⚙ ▾] │
├──────────────────────────────────────────────────────────┬───────────────────────────┤
│                                                          │                           │
│            PreviewStage (one Metal surface)              │   WorkspaceInspector      │
│      actual output geometry, aspect-fit on black         │   (per workspace)         │
│                                                          │                           │
├──────────────────────────────────────────────────────────┤   Media: preparation      │
│ ▶  0:03.457  ━━━━━━━━●━━━━━━━━━━━  0:07.000  1× ⤢        │   Sync:  timing, highlight│
├──────────────────────────────────────────────────────────┤   Studio: Look | Direction│
│ lower pane (VSplitView, capped height):                  │          | Character | FX │
│   Media → queue · Sync → timeline editor · Export → jobs │   Export: video, renderer,│
│   Studio → none (preview gets the full height)           │          destination      │
└──────────────────────────────────────────────────────────┴───────────────────────────┘
```

- **One preview.** `PreviewStage` + `TransportBar` (in `NativeRenderPreview.swift`) sit above every workspace. The same `RenderProof` (compositor + `AVPlayer` clock) is reused when the workspace changes, so the playhead is kept.
- **One status.** The toolbar `ActivityIndicator` (`Workspace.swift`) is the only place that shows the preparation stage, active jobs, progress, the Stop button and readiness. Its popover holds per-job detail (`JobProgress`). Errors use the single window alert. The E27 header logo, left step sidebar with song count, bottom step dots and footer spinner are gone.
- **One primary action.** **Prepare** appears until a queue is prepared. **Export** follows (it switches to the Export workspace). In Export, the inspector's **Export N Videos** button starts the render.
- **Settings menu (gear).** Render Settings, Statistics & Presets, Diagnostics, and Appearance (System/Light/Dark, `@AppStorage("appearance")`).

## Workspaces

| Workspace | Centre lower pane | Inspector | Responsibility |
|---|---|---|---|
| Media (⌘1) | `QueueList`: songs, artwork, lyrics, stems, per-song Character toggle, paste lyrics | `MediaInspector`: preparation status, recognition, separation, experimental acoustic pilot, analysis options, **Prepare** | Media + Prepare |
| Sync (⌘2) | `SyncView(part: .editor)`: word actions and timeline | `SyncView(part: .inspector)`: song, timing status, review passages, highlighting, phonetic review, sources | Sync |
| Studio (⌘3) | none | `StudioInspector`: **Look** (composition, lyrics), **Direction** (Auto Director, intensity, creativity, aesthetic, Regenerate, reduced motion/flashing, details, artwork, musical automation), **Character** (visibility, preset, Matrix/Smooth, Flat/Curved, size, position, hybrid side, performance, Face Editor…), **Effects** | Studio / Look |
| Export (⌘4) | `ReviewView`: destination summary, exported videos, queue | `ExportInspector`: format, frame, renderer, destination, Export, Save Portable Project… | Export |

Progressive disclosure:
- Artwork mode hides the character content in the Character tab and offers **Use Protogen / Use Hybrid** instead.
- Protogen mode hides Artwork framing.
- **More lyric options**, **Direction details**, **Analysis options** and **Edit Modulation Routes** hold the expert controls. The Face Editor sheet keeps the full dial editor.

## Live editing contract

```
StudioInspector edit ─▶ liveLook / liveDirection changes
        │                         │
        │ (220 ms debounce)       │ (debounced; waits for running jobs)
        ▼                         ▼
 schedulePreview()        applyDirectionChange() ──▶ api/studio/director (regenerate:false)
        │                                              │ plan only: no ASR, separation or acoustics
        ▼                                              ▼
 api/studio/gpu-preview { position, words, live look keys } ◀────────┘
        │  Python: copies LIVE_LOOK_KEYS + VISOR_KEYS into prepared settings
        │          (type-checked against DEFAULTS), rebuilds recipe/face track
        ▼
 RenderProof.replaceComposition(recipe) ──▶ same MetalCompositor draws next frame
```

- `LIVE_LOOK_KEYS` (Python, `app.py`) and `StudioModel.liveLookKeys` (Swift, `WorkspaceModel.swift`) are mirrored lists. They include font, size, spacing, position, line gap, line count, colours, palette, waveform, motion, party effect and every face presentation key. They **exclude** analysis settings: engine, separation, stems, format and BPM. Extreme Strobe also stays with preparation, because it changes the export path.
- `faceDials` passes through unchanged, so the asymmetric For Posting dials are never symmetrised (`tests/test_workspace_e28.py`).
- Saved composition is never regenerated on reopen. `loadTrack` records `appliedLook`/`appliedDirection`, and a request is only sent when the live values differ.
- Preview and export share the recipe: export calls the same `render_composition.recipe` with the prepared settings that the live edits updated.

## Preview resource policy (`MetalSurface`)

- When paused, the surface draws on demand (`isPaused = true`, `enableSetNeedsDisplay = true`). It redraws only when the time, size or composition generation changes.
- When playing, a display link runs only if the window is visible (occlusion observer) and no preparation or export job is running (`suspended`).
- The surface skips a draw when the frame time and drawable size are unchanged.
- The visor uses resident GPU geometry and LED buffers (E27). The preview adds no per-frame coverage upload.
- `PROTOKE_PREVIEW_METRICS_FILE=<csv>` records 2-second windows (unique frames, drawn frames, CPU encode and GPU seconds, presented frames, presentation interval mean/p95/max, resident MiB, draw-interval p95/max). Presented-handlers are attached before the present is queued, or Metal does not report the frame. `<csv>.requests.csv` records each recipe request (service seconds, install seconds).

## UI-only preferences (never exported)

`@AppStorage`: `appearance`, `studioInspectorTab`. Window and split sizes use SwiftUI defaults. `renderBackend` (UserDefaults) selects the renderer for this machine and is applied to new queues. None of these are written into project settings.
