# E31 increment 1: native Auto Director planner

## Done
- `macos/Sources/ProtokeDirector`: a Swift port of `director.plan26`, `plan`,
  `visual_layout`, `composition_layout`, `static_plan`, `summary` and
  `director_inputs.Inputs.from_analysis` (phrases, lead-pitch curve, metadata
  identity). It includes Python-exact helpers: MT19937 with string seeding
  (SHA-512), `round`, insertion-ordered dicts, `json.dump` and the canonical
  identity JSON.
- `protoke director plan REQUEST|-` CLI. Bundled in the app as
  `Contents/MacOS/protoke` and passed to the service as `PROTOKE_DIRECTOR_CLI`.
- `native_director.py`: the service plans natively and falls back to Python on
  any failure (missing tool, error, timeout, malformed answer).
- `render_composition.compiled_plan`: caches the compiled directed recipe
  across previews, using stand-in asset paths.
- `director._simplify`: spans longer than 24 points are checked vectorised,
  using the same arithmetic in the same order.
- `OrderedJSON.pythonRepr` fast path for fixed notation. This was checked on
  2M random doubles.

## Evidence
- Oracle (`scripts/director_oracle.py`, research SSD `runs/e31/director-oracle`):
  200 cases from 28 real structures, real and synthetic lyrics, 12 artworks,
  synthetic lead pitch, all controls, locks with previous plans, still plans
  and 2 refusals. Native output matches Python byte for byte on all 198
  planning cases, and both refusals fail.
- Service, Maybe One More, Artwork mode with Director on: the recipe hash is
  identical to the uncached Python run for baseline, font, seed, intensity,
  aesthetic and creativity. Regenerate draws a random seed, so it is not
  compared.
- Old and new `_simplify`: identical `compile_plan` output on 64 oracle plans
  (75.7 s down to 6.0 s in total).

## Measurements (M1, full song)

| Edit | Before | After |
|---|---|---|
| Director-mode styling edit (font, colour) | 1.40 s | 0.02 s |
| Seed / intensity / aesthetic / regenerate (Artwork) | 1.44 s | 0.19-0.23 s |
| Same, curved Protogen | ~4.9 s | 3.46 s (face motion rebuild, E32) |

- Native planner via CLI: 34 ms against Python's 7 ms per replan, mostly JSON
  and process start. In process it takes 25 ms.

## Checks
- Python: 334 tests OK, 1 skipped.
- Swift: 61 tests pass (51 existing plus 10 director tests, including the
  parity test).
- Release audit: 22 private-path findings (unchanged).
- Helper SHA `fbf2e3aa…cba` unchanged. App signature verifies (local only).

Increment 1's open item, clicking Auto and Regenerate in the signed app, was
completed in increment 2.

# E31 increment 2: native plan compiler

## Done
- `DirectorCompiler.swift`: a port of `director.compile_plan`. It turns a scene
  plan into the recipe's layers and signals, for current (scene-plan/2) and
  legacy (scene-plan/1) plans. CLI: `protoke director compile REQUEST|-`.
- Generated images are still drawn in Python. The compiler names them exactly
  as Python does and lists the drawing function and arguments for each;
  `native_director.compile_plan` draws only the missing ones. It accepts five
  known drawing functions and paths directly inside the cache folder.
- `render_composition.compiled_plan` uses the native compiler and falls back to
  Python on any failure.
- numpy's convolution arithmetic, found by experiment on this Mac (numpy 2.5.5,
  arm64): kernels of up to 11 taps use a fused multiply-add chain, longer ones
  use Accelerate's dot product. The port follows both. Other platforms' numpy
  builds may round differently, so byte parity is only claimed for macOS arm64.

## Evidence
- Oracle (`scripts/composition_oracle.py`, `runs/e31/composition-oracle`): 262
  compositions, 198 from the planner oracle and 64 legacy. Native output matches
  Python byte for byte on all 262.
- Real drawing: 4 cases that together use all five drawing functions give
  the same recipe and the same image bytes.
- Service, Maybe One More, native against Python: identical recipe hashes for
  font, seed, intensity, aesthetic and creativity in Artwork, Hybrid and
  Protogen (the last two with the curved face). Regenerate draws a random seed,
  so it is not compared.
- Signed app: Auto and Regenerate use the native planner, and a Regenerate
  during playback updates the preview (`runs/e31/screenshots`).

## Measurements (M1, full song, Artwork, first use of each plan)

| | Python | Native |
|---|---|---|
| Compose step | 0.14-0.16 s | 0.056-0.062 s |
| Whole director edit | 0.17-0.18 s | 0.10-0.12 s |

Returning to a plan already compiled takes about 0.02 s either way.

## Checks
- Python: 336 tests OK, 1 skipped. Swift: 62 tests pass (51 plus 11).
- Release audit: 22 private-path findings (unchanged).
- Helper SHA `fbf2e3aa…cba` unchanged. App signature verifies (local only).
- The first full run caught a crash in the new wrapper when a direction had no
  cache folder. It now falls back, with a test.

## Not done or not verified
- No export was run from the app in this increment. Export uses the same
  `compiled_plan`.
- Not yet native: `music_structure.analyse`, artwork analysis and the image
  drawing (it uses numpy's PCG64 generator). The service still runs in Python.
- Linux and Windows were not built.

## Next
1. E32: native face motion compile; a curved regenerate still rebuilds the
   face (3 s).
2. E29 increment 2: native project save.
3. Rest of E31: `music_structure.analyse` and image drawing.
