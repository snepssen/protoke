# E32 increment 1: native LED mask compiler

## What was slow
Measured in the real service on Maybe One More (4:03, curved face): building
the 11,683 poses takes 0.13 s; turning them into LED masks took 2.73 s. The
masks were ported first.

## Done
- `macos/Sources/ProtokeCharacter`: `FaceGeometry` (the eye and mouth outlines,
  panel bounds and scan conversion of `face_render.py` and `face_matrix.py`)
  and `VisorMotion` (`face_visor.compile_motion`). CLI:
  `protoke character masks REQUEST|-`.
- `native_character.py`: the service sends the poses as exact doubles and uses
  the native track. Python compiles it if the tool is missing or fails.
- Used by previews and exports with the curved face on Metal.
- Two details that byte parity needed: CPython's own `hypot` algorithm (0
  mismatches in 1M random pairs), and panel bounds measured without the
  preset's sharpness, as Python does.

## Evidence
- Oracle (`scripts/character_oracle.py`, `runs/e32/mask-oracle`): 62 tracks,
  57,986 frames. 60 are synthetic, over all 11 built-in expressions with varied
  dials, 20 to 160 columns and all five performance profiles; 2 are captured
  from Maybe One More with For Posting. All 62 are byte-identical.
- Service, native against Python, in Protogen (Classic) and Hybrid (Performer):
  identical recipe and face track for baseline, font, position, face colour,
  seed, intensity, aesthetic and creativity. Regenerate draws a random seed, so
  it is not compared.
- `visual_baseline.py verify`: 45 frames, 0 changed.

## Measurements (M1, full song, curved Protogen, Auto Director on)

| | Python | Native |
|---|---|---|
| LED masks, including process start | 2.73 s | 0.05 s |
| Seed, intensity, aesthetic, creativity | 3.1-3.4 s | 0.46-0.47 s |
| Regenerate | 3.4-3.7 s | 0.77 s |
| First preview | 3.9-4.5 s | 1.34 s |

The remaining face step is about 0.36 s: the poses (0.13 s, still Python), and
moving the poses and the track between processes. Regenerate spends about 0.3 s
more drawing a new background image in Python.

## Signed app
Checked with the 7-second pilot clip in Hybrid: For posting, Matrix, Flat then
Curved, Regenerate Performance, and playback. The curved face drew, sang and
kept its raised corner at rest, and the service logged no errors. The service
was pointed at the bundled `protoke` tool; the fallback is silent, so the app
itself does not show which compiler ran. The timed service runs above used the
same bundled tool. No export was run.

Over bright artwork the curved LEDs look dimmer and more see-through than the
flat ones. The face track and the baseline frames are unchanged by this work,
so this was there before; it is in the backlog.

## Tests
Swift 68 passed. Python 339 run, 2 skipped, 0 failures. Release audit: the 22
old private-path findings. Acoustic helper checksum unchanged.

# E32 increment 2: native poses and flat face

## Done
- `ProtokeCharacter` now builds the whole performance: spelling and measured
  phones to mouth shapes, hand-edited words, vocal evidence, music, stems and
  the E24 pilot lanes, scene intent, blinks, gaze, head, light, and the
  resting face (`Performance`, `Visemes`, `Vocals`, `Blinks`).
- `FlatFace` builds the flat face's timed drawings, solid or Matrix, for
  Classic and for every performance profile.
- CLI: `protoke character visor|flat REQUEST|-`. `native_character.py` builds
  the requests. Python stays the fallback: for a missing or failing tool, and
  for input the request cannot carry.
- A curved track stays as text; the header is appended without parsing it.
- Python's random, round and sum moved to a small shared `ProtokeNumerics`
  target, used by the director and the character.

## A rounding trap
Swift compiles `pow(x, 2)` to `x * x`. Python's `x ** 2` calls the maths
library, which rounds differently for about 1 value in 740. One of the 226
cases caught it. `ProtokeNumerics.power` now keeps the call. The E31 "creep"
camera motion had the same pattern and is fixed; its 262 cases still match.

## Evidence
- Oracle: 226 cases, all byte-identical: 82 pose and LED tracks (81,788
  frames), 82 flat faces (21,632 segments), 62 mask-only tracks. The songs vary
  every input; 20 carry real E24 analyses and 4 are captured from Maybe One More.
- A second set of 440 songs with other seeds, made after the port was finished,
  is also identical (203,540 frames and segments).
- The acoustic evidence in the oracle is synthetic. No saved real timeline of
  that kind was found on the SSD.
- Service on Maybe One More, native against Python: identical recipe and face
  files for curved Classic, flat Classic and flat Performer, for baseline, font,
  position, face colour, face size, seed, intensity and aesthetic.
- `visual_baseline.py verify`: 45 frames, 0 changed.

## Measurements (M1, full song, Auto Director on, seconds)

| | Curved, Python | Curved, native | Flat, Python | Flat, native |
|---|---|---|---|---|
| Seed, intensity, aesthetic | 3.4-3.8 | 0.25 | 3.1-3.5 | 0.48 |
| Regenerate | 3.7 | 0.59 | 3.6 | 0.79 |
| Face size | 0.16 | 0.11 | 0.72 | 0.47 |
| First preview | 4.4 | 1.17 | 4.1 | 1.32 |

The Python columns ran three services at once, so they are somewhat high; the
native columns ran alone. Increment 1 measured 3.1-3.4 s for Python alone.

## Signed app
With the 7-second pilot clip in Hybrid: Smooth, then For posting, Matrix,
Performer, and Curved chosen during playback. All drew, with no errors logged.
An export with the curved face finished: 1920x1080, 60 fps, 420 of 420 frames,
audio and video both 7.000 s, and it looks like the preview.

The see-through LEDs noted above are not specific to the curved visor. The flat
face looks the same once a performance drives its light.

## Tests
Swift 70 passed. Python 340 run, 1 skipped, 0 failures. Release audit: the 22
old private-path findings. Acoustic helper checksum unchanged.

## Still Python in E32
Measuring the voice (`face_audio`), turning acoustic observations into evidence
(`performance_evidence`), reading settings and presets, and writing the flat
face's subtitle text and the visor header.
