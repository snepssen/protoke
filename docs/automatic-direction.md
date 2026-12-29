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

Masks come from Apple's Vision framework (`VNGenerateForegroundInstanceMaskRequest`, macOS 14+).
The local text detector combines line and character quadrilaterals and discards recognised strings.
Faces and salient objects are recorded as candidate regions. Elsewhere a conservative colour-contrast
mask can furnish rim light and the protection layer reserves common title and credit areas.

#### Protected artwork contract

`protoke.artwork-protection/1` uses normalised top-left image coordinates. `text` contains ordered
quadrilaterals, `edgeInset` is measured against the shorter side, and `fallbackBands` records when title and
credit bands are used. `regions` also records faces, foreground availability and salient objects. Add a
same-size grayscale file named `<artwork-stem>.protect.png` next to artwork to protect additional areas.
White pixels add protection. Packed projects carry the manual mask with the artwork.

The app samples the original plate once. It composites animated atmosphere and foreground contour light,
restores unchanged source pixels over the protected areas, then renders karaoke text independently. The
protected texture has solid interiors for glyphs and shadows and a narrow feather outside them. With a
stationary original underneath, the restoration layer cannot leave a displaced duplicate of the title.
Art uses the same contain geometry in preview and export, including when a landscape cover is presented
in a portrait frame. If analysis fails entirely, the original uses a static composition.

Artwork and scene caches are keyed independently. Adding, replacing or removing art, editing the manual
mask and changing semantic analysis can invalidate a scene without restarting recognition. A matching
packed project retains the seed and plan. Scene changes and artwork analysis run outside the job lock,
so playback can continue while the recipe is regenerated.

#### Visual verification

The old native preview allocated a 960×540 composition and defaulted to a 480×270 drawable, which was
then enlarged to fit the window. The old directed artwork was also decoded into analysis layers and
transformed by camera, grading and parallax. Those transforms were already visible in unencoded frames.
The native preview now shares the export composition dimensions and sizes the drawable against window
backing pixels. Half resolution remains selectable. The artwork layer bypasses the legacy FFmpeg cover
resample for directed renders.

`scripts/check_protected_artwork.py` takes local media and a native renderer. It renders corresponding
master-clock frames, asserts pixel stability inside protected regions at the requested sizes and checks
decoded H.264 separately. `protokerender --output - --frame INDEX` emits one unencoded BGRA frame through
the same Metal and IOSurface path as export. Samples can be exercised at 720p, 1080p, 1440p, 4K and portrait
without exporting the full track at every size.

## Controls

| Control | Changes | Does not change |
|---|---|---|
| Intensity (low → maximum) | route depth, camera travel and push, pulse size, particle density | motifs, palettes, scene structure |
| Creativity (low → maximum) | motif layers, how many distinct looks, per-repeat variation, lyric themes | how hard things move |
| Aesthetic (Simple, Elegant, Lovely, Wild) | palettes, motif families, motion character, transitions, lyric colours | — |

Auto draws a new seed and replans from cached analysis. The arrangement is kept with the song until
Auto is pressed again. Reduced motion stills the camera and particle fall and scales routes down,
whatever the aesthetic.

## The performance (`e58`)

New songs, and songs somebody regenerates, are directed as a performance. The plan (version 4) says for each scene
which effect leads, in which colours, how the head dances and how far anything goes. From it and the song's
measurements the app compiles a **score**: curves at 60 values a second and dated events (`PerformanceStage`).
Both renderers draw the score and decide nothing.

| Picture | What plays | What it answers |
|---|---|---|
| Character, **Silk** | Up to six long strips, one for each instrument | Its own loudness and pitch; light runs along a strip when its instrument sets in |
| Character, **Relay** | Two banks of ten frequency bands with falling bars and hanging peaks | The whole song, all instruments together, or one stem for each bank |
| Character, **Automatic** | Hands over between the two with the music | Drops, peaks and instrumental parts bring the bars; no effect leads three scenes in a row |
| Artwork | Warm light from lamps and windows painted in the picture, haze, distant light in an open night sky | Voice, chords, pads and changes of the arrangement |

- **Head.** A figure eight whose corners fall on the beat, a sway, a nod, or stillness. It shrinks where the beat is
  unsure, rests before a change, and halves its pace above 150 beats a minute. Mouth, eyes and expression stay with the character.
- **A whole song.** Loud parts take turns in colour and dance. With *Automatic* and at least moderate creativity they grow
  from one to the next, and the last climax is the largest and brings ribbons and bars together.
- **Character over artwork.** Its dance ends where the picture's lettering begins. Where it stands is the *Placement* setting.
- **Artwork** always fills its frame. Up to two clear subjects may breathe inside their own outline; lettering and edges
  never move, though light falls on them. Lamps, sky and subjects are found automatically (`StageArtwork`). What is not
  sure stays still and dark. Fireworks need an open night sky and a song that sings of them.
- **Stems.** Each keeps its own name. Without stems the low and high ends of the mix lead strips and claim to be no instrument.
- **Effects one by one** (`EffectChoices`). Each effect can be left out or drawn up to twice as strong. *Absurdity* raises
  the reach of all of them and bends the picture with the `motion` effect. These are factors in the recipe: they make no new
  plan and no new score. With ribbons or bars turned off, the plan is made for the other alone.
- **Motion & light** (`MotionStage`) can run beside the director, behind the character. It is off until somebody asks for it,
  so older songs keep their picture.
- **Lettering** taller than two fifths of the artwork is not believed. The detector once took spotted fur for one enormous letter.
- **Controls.** Intensity sets how far and how bright, creativity how often effects and colours change, aesthetic the
  colours, and the profile the manner of it all. A moderate Cinematic song with Silk or Relay has the looks as the owner accepted them.
- **Reduced motion** leaves about a quarter of the dance and no events. **Reduced flashing** keeps light at the accepted level.
- **Saved** with the project: plan, seed, score and settings. An opened song draws the score it was saved with, whatever
  a later version would make of it. The height, baseline and reach of the bars are constants of the recipe and need no new score.

Earlier arrangements (`e54`, `e27`, `e26`, `classic`) stay as they are until somebody regenerates them or chooses a performance.

## Profiles and the stage of `e54`

A profile sets the three controls and also how the stage behaves (`Director.stages` in `DirectorStage.swift`):

| Profile | Camera | Push on the beat | Light |
|---|---|---|---|
| Precision Karaoke | still | none | almost none |
| Gentle Motion | slow endless path | none | soft |
| Cinematic | endless path, slow approach | light, once a bar | soft, a few beams |
| Electronic | faster path | every beat | beams, colour shifts |
| Party Hard | widest path, lean | strong, every beat | most beams and light on the beat |

Intensity scales all of it, and the role of each section gates it: about 30 % in quiet passages, all of it in
drops. Movement and light follow the song's own beats, bass and transients, and stems where the song has them.
In the songs measured, the brightness of the whole picture made no change of 10 % or more in under a second.

Artwork with **Moves and lights up** travels as one flat piece. When it has lettering near its edges it stands
a little smaller on a stage of its own colours, so the lettering stays in the picture. **Lights up only** and
**Stays still** keep it in place.

The numbers are written into the plan (version 3, `directorGeneration: e54`).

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
  heuristic or stays one layer. These paths have not run on Windows or Linux graphics hardware
  in this pass.
