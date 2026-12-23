# E30 increments 1–2: dependency-aware look edits

**Increment 2 (flat face) is summarised in §7.** Sections 1–6 describe increment 1.

Branch `claude/protoke-e30`, from E29 `830b32d`, in the `protoke-e29` worktree. Artefacts are in `Research/Protoke/runs/e30`. Everything is local: nothing pushed or published.

## Summary

E30's brief assumed the 1.5–3 s look-edit delay came from the Python recipe rebuild. I measured first, and it did not. Lyric styling and the recipe take 3–30 ms on a full song. **The face track** caused the delay: it was rebuilt on every look edit, because its cache key included every setting, the font among them.

This increment fixes that without porting anything:
- **Lyric-only settings** (font, size, colours, spacing and so on) no longer invalidate the face track.
- **The curved visor track** is split into expensive motion (LED patterns and frames) and a cheap header (colour, glow, placement, scale). The preview reuses the motion when only header inputs change.

Both changes are byte-exact: the cached output equals a fresh build.

## 1. Where the time went

Measured with `scripts/profile_look_edit.py`, which starts `app.py --native-service` the way the Mac app does. It prepares Maybe One More (4:03, reusing its sidecars), then sends the app's preview request for cumulative look edits. Per-step timings come from an opt-in timer in `studio_gpu_preview` (`PROTOKE_PREVIEW_PROFILE`).

| Full song, service time per edit | Before | After |
|---|---|---|
| Artwork mode, any look edit | 7 ms | 7 ms (unchanged, already fast) |
| Flat Matrix face: font, highlight colour, size | 2.09 s | **12 ms** |
| Flat Matrix face: lyric position, line count, face glow, face colour | 2.09 s | 2.1 s (still rebuilt, see §4) |
| Curved Matrix face: font, highlight colour, size | 2.99 s | **8 ms** |
| Curved Matrix face: lyric position, line count, face glow, face colour | 2.99 s | **57 ms** |

Before the fix, the face step took 2.08 s of a 2.09 s flat-face edit. The lyrics took 3 ms and the recipe under 1 ms. A cProfile of the rebuild puts the time in per-frame face geometry: eye outlines and Matrix cell rasterisation. Lyric position and line count *do* move the face, because the director places it above the lyric block. That is why the curved face needs a new header for those edits, though not new motion.

**In the signed app** (`runs/e30/metrics/app-edits.requests.csv`), curved For Posting, full song. Service time is the round trip as the app measures it; install is applying the recipe.

| Edit | Service | Install |
|---|---|---|
| Switch to Curved (a real rebuild) | 3.05 s | 0.08 s |
| Face position Lower | 0.10 s | 0.06 s |
| Glow off | 0.10 s | 0.06 s |
| One line | 0.09 s | 0.08 s |
| Large lyric size | 0.02 s | 0.09 s |

Each of these edits finishes in under 200 ms end to end, against the brief's 250 ms target. Screenshots `runs/e30/screenshots/01–02` show the results rendered correctly: the curved face lower with no glow, and one large line.

## 2. What changed

`app.py`:
- `LYRIC_ONLY_KEYS`: the live look keys that only style lyrics. `accent` is deliberately excluded, because the face colour falls back to it.
- `face_settings()`: the preview's face cache key now uses this subset.
- `placed_face_settings()`: the director's visor region, factored out of `build_face_track` unchanged.
- `visor_motion_identity()`: what the compiled motion depends on: words, face settings minus header keys, whether the plan has a layout, and each scene's start and character intent.
- The preview first reuses the whole face file, then cached motion with a new header, and only then rebuilds.

`face_visor.py`:
- `compile_track` is now `{**compile_motion(...), **header(config, settings)}`.
- The key order is unchanged, so the JSON is byte-identical to before. I checked this against the previous commit's module on four settings cases.

## 3. Evidence that nothing visible changed

- **`tests/test_face_identity.py`** (7 tests, new):
  - Every lyric-only key is changed in turn, and the flat `.ass` and curved `.visor.json` tracks stay byte-identical.
  - Face colour, glow, accent and scale still change the track and its key.
  - Recombining cached motion with a new header equals a fresh build for every header edit, with and without a director layout.
  - The motion key changes when visor controls, seed, blink, columns, profile, preset, scenes or words change.
- **End to end:** seven cumulative edits on the curved face, then a fresh service started with the final settings. The visor and lyric files are byte-identical (`runs/e30/profile-after/look-edits-curved-*.json`).
- The visual baseline is unaffected. The renderer is unchanged, and the baseline renders stored recipes.

## 4. Not fixed

- **The flat face** (Matrix and Smooth) still takes 2.1 s for face colour, glow, face position, lyric position and line count. Its subtitle track writes colour and position into every event, so those edits redraw it. There are two ways forward, and both are E30 increment 2:
  1. Draw the flat face from cached poses with colour and position applied afterwards.
  2. Move the flat Matrix face to the native visor path, which changes its glow from libass to Metal and needs a visual decision.
- The recipe and lyric presentation are still Python. They are now known to be fast, so porting them is about removing Python, not about latency.
- Swift sources did not change, so the 51 Swift tests were not re-run.

## 5. Tests and checks

| Check | Result |
|---|---|
| Python | **325 ran**, 1 skipped, 0 failures (E29: 319). 6 of the new tests are in `test_face_identity` |
| Old against new `compile_track` | Identical JSON on 4 settings cases |
| Release audit | **22** findings, all pre-existing. My E29 report and handover had added 2; they now use relative paths |
| Qualified helper | `fbf2e3aa…cba` in the rebuilt app |
| Signature | `codesign --verify --deep --strict` passes. Ad hoc signature, not notarised |

## 6. Next

1. **E30 increment 2:** flat face edits under 250 ms (see §4).
2. **E29 increment 2:** native project save and relink.
3. **E30 increment 3:** port lyric presentation and the recipe builder behind a recipe-parity oracle.

## 7. Increment 2: the flat face

`face_render.build_face_ass` is now two passes:
1. `face_motion()` computes poses, outlines, light levels and head offsets. This is the expensive part, and it is cached.
2. `render_face_ass()` applies colour, glow, placement, director region and size. The drawing strings are cached per pixel scale.

The preview keeps the motion under `visor_motion_identity`, the same key the curved visor uses. `build_face_track(reuse=...)` takes the cached motion and returns it.

| Full song, flat Matrix For Posting, service | Before | After |
|---|---|---|
| Font, highlight colour, size | 2.09 s | 12 ms |
| Lyric position, line count, face glow, face colour | 2.09 s | **0.11 s** |
| Face size slider | 2.09 s | 0.55 s |

**Evidence:**
- `build_face_ass` output is byte-identical to the previous commit's on 16 combinations: Matrix and Smooth, classic and expressive character, glow on and off, with and without a director region.
- `FlatMotionTests` shows that a reused motion rendered with a new colour, glow, placement, size or accent equals a fresh build, for both styles and both performance profiles.
- End to end, seven cumulative edits produce face and lyric files byte-identical to a fresh service started with the final settings (`runs/e30/profile-flat`).
- Python: 326 ran, 1 skipped, 0 failures. Release audit: 22.
