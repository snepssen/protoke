# Acoustic reconciliation before E34

A bounded check that the E3–E24 acoustic work still runs in the shipped app.
Nothing was retrained, no threshold changed and the E24 helper is unchanged
(`fbf2e3aa…cba`). The full inventory is in
[ACOUSTIC_CAPABILITY_LEDGER.md](../ACOUSTIC_CAPABILITY_LEDGER.md), the design in
[ACOUSTIC_ARCHITECTURE.md](../ACOUSTIC_ARCHITECTURE.md).

## Found and fixed

1. **The pilot's highlights had vanished.** The pilot ran and reported "ready",
   but none of its sounds reached the screen for words whose start falls between
   two samples. That is most words since the music model came back. In the
   seven-second fixture, 7 words had sounds and none showed. Now 6 do. The
   seventh has a last sound shorter than one display step.
2. **Published words were cut to remove overlaps.** They now keep their measured
   ends. Only the displayed copy is cut. Coarticulated sounds and second voices
   stay in the evidence.
3. **Songs with hand-corrected timing got no vocal evidence** for the face and
   director. They do now, and the corrections do not move. A saved project made
   without that evidence keeps its look.
4. **Missing stages were silent.** Every song now lists what each stage did, in
   Sync under Analysis. Settings lists what this computer can run.
5. **Caches ignored the ONNX Runtime version.** It is now part of the key, so the
   first Prepare after this update analyses each song again.

## E24 with the new timeline

Compatible. The archive (1,616 words, 1,429 roles, 1,424 variants), the five
fresh recordings and the full 303.6-second song reproduce E24 exactly. Acoustic
occurrences do not change with the words. E24's Studio check failed before fix 1
and passes now.

## Word timing

Words needing a fix at 100 ms, development / evaluation:

| | Published | Displayed |
|---|---:|---:|
| Today | 399 / 242 | **358 / 210** |
| E12 adaptive | 368 / 200 | 342 / 193 |
| E13 selected | 360 / 203 | 336 / 186 |

E13 still helps on top of the overlap fix, but still moves 6 correct evaluation
starts, against a budget of 1. Nothing was promoted. These excerpts have been
used in many passes.

## Sounds without words

Wordless events reach the face (pitch, voice, attacks, sound class) and the
director (wordless activity and pitch). New tests drive the face with a low hum-like
sound, a narrow tone, noise and a rising pitch, without words. Each gives a
different mouth. Nothing names the vocalisation.

## In the app

"O Come, Save Me" (5:04, 48 kHz, supplied vocal stem, no lyric sheet), prepared
from a fresh copy in the signed app with the pilot on:

- The first attempt failed at the end: the app could not read the prepared song,
  because this pass's new stage record had one wrongly typed value. Fixed, and
  now covered by a test that decodes a real packaged song.
- After the fix the pilot measured 3,649 occurrences, E24's own figure for this
  song. 485 highlights inside words reached the lyric track and none overlap.
- Sync, Studio playback, For Posting in Matrix and the Export page all worked.
- The export has all 18,216 frames, and picture and sound are both 303.6 s. Its
  frames show **s**, **t** and **ar** of "star" lighting in turn (`$R/e33/acoustic/app-star.png`).
- A 22.05 kHz copy of the test clip, which the pilot is not qualified for, showed
  "Not qualified" in the Analysis list, and kept its ordinary timing.

`packaged_health.py` passes all seven cases on the same build: fresh audio, reuse,
no models, no runtime, broken runtime, broken qualification and hand-corrected
timing.

The Analysis list was seen opening by itself. Opening it by hand was not confirmed:
no disclosure row in the app reacts to background automation.

## Tests

376 Python tests (1 skipped) and all Swift suites pass. 45 of 45 baseline frames
are unchanged. The release audit has the 22 old private-path findings.


## Limits

- After a second voice finishes, the held word beneath it is not highlighted again.
- The pilot can divide a wrongly recognised word when no lyrics contradict it.
- Vocal events still need the music model to be installed.
- The counter-line rule from E6–E7 was never brought into the app.
- `packaged_health.py` needs the installed models, so CI does not run it.
- Linux and Windows were not built.
