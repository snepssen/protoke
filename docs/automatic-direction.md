# Automatic creative direction

Protoke 2 adds an analysis-first path from a song to a finished music video. The user supplies the
music and, optionally, lyrics, stems and artwork. Protoke analyses them once, plans a complete visual
arrangement, and renders it with the existing Metal and wgpu renderers. The user steers the character
of the result with three controls rather than configuring individual effects.

The director is off by default (`director: false`), so existing projects render exactly as before.

## Pipeline

```
import ─► Recognise Lyrics ─► acoustic performance pass ─► musical structure ─► artwork analysis
                 │                     (protokealign perform)        │                 │
                 ▼                                                    ▼                 ▼
          word timeline ──────────────────────────────────────► scene plan (seeded) ◄─ controls
                                                                      │
                                                                      ▼
                                                         composition recipe v1 ─► preview and export
```

Each stage has its own cache. Recognition and acoustic inference are not repeated when visual
settings change.

| Stage | Module | Cache | Cost (M1, 16 GB) |
|---|---|---|---|
| Stem evidence | `stem_evidence.py` | `cache/musical` | existing |
| Acoustic performance | `acoustic_performance.py` → `protokealign perform` | `cache/recognition/performance` | about 100 s for a 265 s song; peak about 4 GB (30 s windows), about 2 GB in low-memory mode |
| Musical structure | `music_structure.py` | `cache/musical/structure` | 0.2–0.4 s once evidence exists |
| Artwork | `artwork.py` + `protokealign artwork-mask` | `cache/artwork/<sha>` | about 3 s per image |
| Scene plan | `director.plan` | `<audio>.scene.json` | under 0.2 s |
| Recipe | `director.compile_plan` | `cache/director` (generated images) | a few seconds the first time; images are reused |

## Data contracts

All times are seconds on the master audio clock unless stated; recipe curves use microseconds, as the
renderers do.

### `protoke.music-structure/1`

- `tempo`: `bpm`, `variable`, `method`, and per-window `local` estimates with confidences. A variable
  tempo is reported, not forced to a constant. `meter` gives beats per bar and the downbeat confidence.
- `events`: `beat`, `downbeat` and `transition` (with tags).
- `sections`: contiguous, covering the song from 0 to the end. Each has `label` (repetition group),
  `repeats` and `repeatSimilarity` when it resembles an earlier section, `energy`, and `tags` with confidences:
  `intro`, `outro`, `quiet`, `instrumental`, `build`, `drop`, `breakdown`, `peak`. Verse–chorus form is
  not assumed; through-composed songs get a different label for every section.
- `channels` on one grid (`grid`, 50 ms): `energy`, `bass`, `drums`, `brightness`, `tension`,
  `beatPulse`, `downbeatPulse`, and with a vocal source `vocalActivity`, `vocalPitch` (relative to the
  song's median note, in octaves, clipped to ±1) and `unlabelledVocal` (vocal events with no linked word).
- `methods` and `provenance` say how each channel was obtained.

### `protoke.scene-plan/1`

Stored in `<audio>.scene.json` with the master's SHA-256 and a key over the controls, seed and inputs.
It is also packed into portable projects, so a reopened project keeps its arrangement exactly.

- `seed`, `controls` (`intensity`, `creativity`, `aesthetic`, `reducedMotion`, `photosensitiveSafe`).
- `palette`, `typography` (lyric colours), `themes` (keyword matches, labelled `"method": "keyword match"`).
- `limits`: at most 3 luminance pulses per second, a maximum exposure step, and camera travel.
- `scenes`: one per musical section, with `role`, `depth` (how much of the choreography it receives),
  `motif`, `palette`, `camera`, `transition`, `particles`, `rim`, `typography`.

`director.compile_plan` turns a plan plus the structure channels into recipe v1 layers, curves,
signals and routes. Preview (`studio_gpu_preview`) and export (`render_item` → `render_video`) both call
`render_composition.recipe(..., direction=...)`, so they draw the same choreography.

### Artwork analysis

`artwork.py` never changes the user's file. It writes, at the artwork's own aspect ratio:
`subject.png` (cut-out with feathered alpha), `background.png` (subject region filled from its
surroundings), six `rim-<n>.png` outline sectors, and `analysis.json` (method, coverage, faces,
salient boxes, palette, light direction, quietest third for text).

Masks come from Apple's Vision framework (`VNGenerateForegroundInstanceMaskRequest`, macOS 14+). It is
part of the OS, so there are no downloaded weights or licences to manage. Detected faces are kept
inside the subject so background distortion never warps them. Elsewhere, a colour-contrast heuristic
is tried and used only when its mask is compact and plausibly sized. Otherwise the artwork stays one
layer.

## Controls

| Control | Changes | Does not change |
|---|---|---|
| Intensity (low → maximum) | route depth, camera travel and push, pulse size, particle density | motifs, palettes, scene structure |
| Creativity (low → maximum) | motif layers, how many distinct looks, per-repeat variation, lyric themes | how hard things move |
| Aesthetic (Simple, Elegant, Lovely, Wild) | palettes, motif families, motion character, transitions, lyric colours | — |

Auto draws a new seed and replans from cached analysis. The arrangement is kept with the song until
Auto is pressed again. Reduced motion stills the camera and particle fall and scales routes down,
whatever the aesthetic.

## How the composition responds

- Scene depth follows the section role: a quiet passage gets little choreography, a build accumulates
  camera push and tension, a drop changes look and camera (a cut at high intensity, otherwise a dip).
- Luminance pulses follow downbeats; Wild uses beats only when they stay within 3 per second.
- Frame-aligned motifs (border glow, light leaks, bokeh, lines, waves) never scale or move: they breathe in
  brightness. The border glow sits on the picture's edge, so the frame itself seems to glow. Over supplied
  artwork, motifs keep clear of the middle, where the subject and lyrics are.
- With a subject: the cut-out shares the background's zoom, tilt, light and pulses (the background is not
  distorted) and leads it by only 20% of the camera drift for depth; none with reduced motion. The cut-out
  carries a margin of the original picture (about 1/45 of the width) so parts the mask misses travel with
  the subject, and the plate is filled over a wider region (1/28) so nothing of the subject is left behind. The six
  rim sectors are independent channels (bass, drums, brightness, vocal activity). Vocal pitch moves a
  light spot around the outline. The composition itself is the equaliser.
- Lyrics keep their stable layout. Pitch moves the whole lyric layer by at most 2.5% of the frame
  height. Dense passages use the existing adaptive phrase presentation.
- Vocal sound with no recognised word drives an abstract glyph. No text is invented.

## Platform notes

- The structure analysis, director and recipe are Python + NumPy and run on every platform. The
  recipe is renderer-neutral (Metal on macOS, wgpu elsewhere).
- The native acoustic pass and Vision artwork masks are macOS-only today. On Windows and Linux, words
  keep their ASR timing, `vocalActivity` comes from a vocal stem when available, and artwork uses the
  heuristic or stays one layer. These paths are implemented but not run on Windows or Linux hardware
  in this pass.
