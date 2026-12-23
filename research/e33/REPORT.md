# E33 increment 1: native speech recognition

## Done
- `ProtokeRecognition` (Swift, Foundation only) runs Parakeet TDT from audio
  samples to timed words: mel features, quiet-point splitting, encoder, greedy
  TDT decoding and word merging.
- `COnnxRuntime` opens ONNX Runtime's C API at run time, as `voice-core` does on
  Linux. Nothing links it, so `protokealign` and the qualified acoustic helper
  are unaffected.
- CLI: `protoke recognise --model DIR [--library PATH] SAMPLES|-`.
- `transcribe/native.py`: the Parakeet (ONNX) engine uses the tool when the app
  has it, and Python's `onnx-asr` if the tool fails. With the tool and the
  weights in place, no Python speech package is needed.
- `macos/build.sh` bundles the runtime and its licence when
  `PROTOKE_ONNX_LIBRARY` names a library (35 MB).
- Cancelling is noticed within half a second during recognition.

## Evidence
- 11 recordings, 2341 words: every word, start and end is identical to
  `onnx-asr` with the same samples, weights and runtime version. Seven are 85 to
  318 s long; the four above 150 s exercise the splitting. One is Polish, which
  this English model does not support: that checks parity, not accuracy.
- The packaged backend, with `onnx_asr`, `onnxruntime`, `huggingface_hub` and
  MLX blocked, recognised Maybe One More with the same 228 words. Cancelling
  took 0.41 s and left no process or transcript.
- This is implementation parity. It says nothing new about accuracy.

## Automatic stays on MLX
On Maybe One More (243 s), MLX takes 9.8 s and 1.4 GB; native ONNX takes 24.7 s
and 3.1 GB on the CPU. The two also find different words: 194 against 228 there,
nearly the same on two shorter songs. Which is right was not judged. "Automatic"
on Apple silicon is therefore unchanged, and still needs Python.

## Tests
Python 349 run, 1 skipped, 0 failures. All Swift suites pass, 6 tests of them new. Visual baseline: 45 frames, 0 changed. Release audit: the 22 old
private-path findings. Acoustic helper checksum unchanged.

## Not done
- FFmpeg still decodes the song. The tool takes samples, not audio files.
- Model download, checksums, resuming and removal are still Python.
- Choosing the engine was not clicked through in the app, because the choice is
  a saved preference. The packaged backend was driven directly instead.
- The multilingual v3 model was not compared; its weights are not here.
- Linux and Windows were not built.

# E33 increment 2: the music-lyrics model runs again

## What was wrong
Builds up to E12 linked ONNX Runtime. From E23 on they were built without it, so
the installed music-lyrics model never ran and words kept the recogniser's raw
timing. Nothing showed an error. This was a packaging slip, not a decision.

## Done
- `ProtokeOnnx` holds the runtime wrapper. Recognition and the music model both
  open the library the app bundles. The model, windows, thresholds and fusion
  are unchanged.
- The app now bundles ONNX Runtime **1.24.2**, linked from Microsoft's static
  release by `macos/onnxruntime-library.sh`. The music model is quantised and
  1.32 rounds it differently. Other versions keep separate cached results.
- Reopened projects keep saved timing when they were made without this pass, and
  songs with hand corrections are not re-timed. Before this guard, a saved
  project changed from 205 to 215 timed words on reopening.
- Settings says when music-aware timing works but phoneme timing does not.

## Evidence
- Maybe One More, whole song: model output and finished timeline are identical
  to E12's, apart from run times.
- On 1.32 the same song gets two extra words and six starts move by over 20 ms,
  the largest by 231 ms. Those results were not scored.
- Speech recognition is identical on 1.24.2 for all 11 recordings.
- Against the hand-timed E3 excerpts (E8's saved results, same scorer):

| Words needing a fix at 100 ms | Recogniser only | With the music pass |
|---|---:|---:|
| Development (1,064 words) | 695 | 399 |
| Evaluation (662 words) | 366 | 242 |
| Typical start error, evaluation | 68 ms | 35 ms |

  Those runs used lyric-corrected words, so a song without lyrics may gain less.
- The Auto Director and both faces give the same result as Python on this real
  vocal timeline, for 10 of 10 edits. Earlier tests used synthetic ones.
- Signed app: Maybe One More prepared with 134 starts refined and 11 words
  recovered.

## Cost
The first preparation of a song takes longer. Maybe One More (243 s) took 125 s
and 4.0 GB in E12's run, and 131 s and 3.4 GB today while the test suite was
also running. Results are cached. Macs with 8 GB use the existing low-memory
mode (138 s and 2.1 GB in E12), which was not run again.

## Is there something better in the earlier passes?
Reviewed E9 to E24 for sound identification from the spectrum.

- **Finding sounds.** E9's network found sung attacks and releases with F1 .805
  against .673 for the plain spectral method. E17 recovered 221 of 459 complete
  sounds with both edges within 30 ms, at 44.5% precision.
- **Naming sounds.** E21 is the best: with the sound's position given, it chose
  the right one of five families for 132 of 175 spans, and 100 of 125 on
  independent singing. These are families such as vowel or noise, not letters.
  Nasals and closures stay weak.
- **In the app.** E24 ported this line natively. It is the opt-in Experimental
  acoustic pilot, for highlighting inside words.
- **Word timing.** E12 and E13 beat the music pass (200 and 203 fixes against
  242) but moved some correct words, so they were rejected. Both start from the
  music pass, as does the pilot. They add to this model and cannot replace it.

## Not done
- The separate phoneme (IPA) pass still has no runtime, so each preparation logs
  "This build has no native ONNX Runtime backend" and continues.
- E13's word timing was not revisited.

# E33 increment 3: native audio decoding, and the phoneme pass restored

## Native decoding
- `ProtokeAudio` reads any one- or two-channel file macOS can open, resamples it
  and mixes it down the way FFmpeg does. CLI: `protoke audio decode|info`.
- `audio_decode.py` uses it for recognition, stem evidence, tempo, waveforms,
  vocal measurement and the party motion. If it refuses a file, FFmpeg decodes it.
- WAV, FLAC, AIFF and ALAC test clips are identical to FFmpeg 9.0.2 in all six
  conversions, except one float-WAV sample that differs by one 16-bit step.
- 13 whole songs, 78 comparisons: every sample is equal except 36 of 43.7
  million in the 16-bit waveform path, each one step apart.
- Compressed files are close, not identical. The largest differences are 3e-5
  for MP3, 5e-6 for Apple's AAC, 2.6e-3 for Opus, and 0.05 at the very start of
  AAC made by FFmpeg.
- It is not faster: 5.3 s of work for 13 songs against FFmpeg's 3.1 s. It is
  there to remove a dependency.

## Words were being dropped
The step that builds the shown timeline refused any word that overlapped the one
before it, even by 10 ms. The music pass often leaves such small overlaps. Maybe
One More without a lyric sheet showed 204 words; 215 are shown now, and 21 words
came back. The old phoneme pass went through the same step, so it lost words too.

The timeline now ends a word where the next one starts. Hand-timed words are
never trimmed. An unwritten sung word may shorten a lyric by at most 80 ms.

Scored on the eight hand-timed excerpts, vocal stem, words matched to the lyrics
(fewer is better):

| | Dev fixes (1,064) | Dev missing | Eval fixes (662) | Eval missing |
|---|---:|---:|---:|---:|
| Music pass output, before the timeline step | 399 | 102 | 242 | 32 |
| Timeline as it was, no phoneme pass | 594 | 360 | 337 | 176 |
| Timeline with the phoneme pass as in E12 | 565 | 315 | 322 | 159 |
| Phoneme pass moving edges, overlaps trimmed | 371 | 102 | 213 | 32 |
| **Now, with or without the phoneme pass** | **358** | **102** | **210** | **32** |

These excerpts have been used in many passes, so this is not a fresh test.

## The phoneme pass
- `NativeONNXPhonemeModel` opens the bundled ONNX Runtime 1.24.2. Its output is
  identical to E12's build on the first excerpt.
- It moved word edges for the worse, so it no longer moves them. It adds sounds
  inside words, and may add a word only where nothing else is sung. All three
  words it recovered in the excerpts whose reports could be matched were right.
- It covers little: 180 of 1,757 words on isolated vocals, 2 of 215 on the Maybe
  One More mix.
- Cost, once per song: 17 s and 1.5 GB for 85 s of audio.
- The `PROTOKE_ONNX_PACKAGE` build option is gone.

## What the later passes improve
From the benchmark files, same excerpts, words needing a fix at 100 ms. E12 and
E13 use 1,064 and 662 references; E18 and E19 use 1,041 and 660.

| Pass | Dev | Eval | Correct edges lost, dev / eval | Verdict |
|---|---:|---:|---:|---|
| Music pass (E8) | 399 | 242 | - | In the app |
| E12 adaptive | 368 | 200 | 20 / 12 | Rejected: spoils correct edges |
| E13 selected | 360 | 203 | 3 / 7 | Rejected: over its budget for lost starts |
| E18 pronunciation (music pass there: 382 / 240) | 481 | 280 | 178 / 102 words | Worse |
| E19 competition (music pass there: 382 / 240) | 456 | 278 | 105 / 55 words | Worse |

Trimming overlaps reaches 358 and 210 without a model. Whether E13 adds anything
on top was not tested.

Inside words, with the word's position given (48 edges, within 30 ms):

| Method | Edges placed | Right |
|---|---:|---:|
| Even spacing | 48 | 12 |
| E19 | 31 | 26 |
| E20 joint | 36 | 31 |
| E22 combined | 40 | 37 |
| E22 protected (cautious) | 25 | 25 |

On predicted word positions the cautious E22 path placed 15 of 44 edges, all
right. E24 ported that path. It is the opt-in Experimental acoustic pilot.
No later pass retuned the old phoneme pass. They replaced it.

## Saved work
- Two saved projects, one from before the music pass and one from the last
  increment, reopen with every word unchanged.
- Songs with hand corrections keep them. A song folder without corrections gets
  the fuller timeline when it is prepared again.

## Not done
- FFmpeg still decodes files with more than two channels, and everything on
  Linux and Windows. FFprobe still reads compressed files' details.
- The changed CI workflow for the phoneme model was not run.
- Model download and vocal measurement are still Python.

## Tests
Python 358 run, 1 skipped, 0 failures. All Swift suites pass. Visual baseline: 45
frames, 0 changed. Release audit: the 22 old private-path findings. Acoustic
helper checksum unchanged. The signed app prepared Maybe One More from the song
alone: 215 words, none overlapping, 18 with sounds. The final build after that
check changed only build options, a Settings sentence and an unused status field.

## Acoustic reconciliation
A later check of all E3-E24 acoustic work against the shipped app is in
[ACOUSTIC_RECONCILIATION.md](ACOUSTIC_RECONCILIATION.md).
