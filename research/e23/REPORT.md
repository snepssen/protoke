# Protoke E23 research report

E23 delivers an **opt-in Mac acoustic pilot**. Swift ran the E9 spectral and YIN path, E9/E10 model inference and independent endpoint detection over eight full-length sources. The app used a separately validated E22 strict-additive cache to demonstrate actual-text highlighting through review, reopening and Metal export. Fresh E23 observations remain diagnostic. The stable recognition pipeline, every benchmark word clock and the For Posting preset remain authoritative.

## 1. What runs natively?

The pilot uses AVFoundation for PCM decode, channel reduction and cross-source rate conversion. Swift and Accelerate compute source-clock periodic-Hann windows, arbitrary-length FFT and power, mel and band trajectories, YIN pitch and activity, E9/E10 context and model outputs, and exact-grid attack and release candidates. It exposes friction, renewal and continuity scores when the local research weights are available. The emitter preserves each unassigned event and a pitch/activity trajectory without text. In signal-only mode it emits diagnostic spectral-change candidates with distinct provenance.

The existing Mac studio starts the native helper after normal Recognise Lyrics processing, with the prepared vocal source or mix, a compatible local weights bundle when present, and an isolated evidence cache. Python still handles the existing Studio orchestration and projection into its presentation contract. The native analysis helper itself has no Python or Torch runtime dependency.

## 2. How closely did the port reproduce research?

All **93 E9 onset and release candidates** across 11 test vectors matched at the exact source sample. Feature arrays were identical across chunk sizes. E10 scores changed by up to 1.4e-7 between chunk configurations and the decisions were identical. The largest E9/E10 model score differences against research were 0.00524 and 0.00421. Source-rate PCM, small power vectors and common voiced pitch matched within the measured bounds.

Quiet, stereo, glide and processed-chop features exceeded the frozen aggregate dB/shape tolerance. The processed case reached 2.88 dB maximum and 0.801 dB at P99.9. The 44.1 kHz to 48 kHz AVAudioConverter comparison kept the expected sample count and had zero measured integer lag on the tone, with different sample values from SciPy polyphase. The data does not establish parity for the E16/E17 occurrence pool, E21 calibrated identity decisions, E22 ownership and pronunciation reassociation, or fresh published landmarks.

## 3. Can it run on full songs within practical limits?

The native acoustic stages completed on eight full-length sources from 206 to 378 seconds. Cold analysis took **6.54–15.86 seconds** per source on the 16 GiB M1 MacBook Pro. Warm cache verification took **0.09–0.41 seconds**. The highest measured cold process RSS was **453 MiB**. A separate instrumented long-song run rose about **402 MiB** above the startup high-water mark with identical evidence. That measures the helper process. Whole-app memory and an 8 GiB machine were outside this test.

The pilot used supplied leads, a backing lane, mixes and cached extracted vocals. The existing UVR workflow separated one seven-second control using an installed model in 17.30 seconds, then reused the cached stem. Existing MLX Parakeet recognised 290 words on a complete conventional song in 10.54 seconds. The retrospective source reports keep fresh native observations, cached recognition and E22 compatibility coverage distinct. Full-song completion of the later acoustic ownership and orthographic stages remains open.

## 4. How much supports sound-group or syllable highlighting?

Across the eight frozen E22 excerpts, strict projection preserves 817 landmark-bearing words and 1,429 accepted landmarks. On the archived clocks, **686 words** have an internal sound display cut, **44** have a syllable cut, and **694** have a mixed adaptive cut. In mixed mode 922 fall back to a whole word. These are excerpt eligibility counts. Full-song native analysis supplied no newly publishable phonetic timestamps. Where a user’s actual word spelling, clock, confidence, or lock diverges from the cached reference, that word uses an existing reliable presentation.

## 5. Did preview and export agree?

Yes for the tested cue on the private seven-second *O Come, Save Me* fixture. The app exposed Word, Syllable, Sound group and Automatic adaptive modes. In Sync, the signed build switched from Play to Pause, progressed at 0.5×, scrubbed back to 2.10 seconds and opened the actual Metal Composition Preview. The middle of *face* was visibly highlighted at that position.

The native raw preview compositor and decoded H.264 frames selected the same lyric cue at 30 and 60 fps. The 2.070 s presentation cut first appeared at 2.100 s and 2.083 s respectively. The frame quantisation delays were 30.0 and 13.3 ms. Streams contained 210 and 420 video frames with contiguous presentation timestamps and reported audio/video end agreement. This compares one cue and selected frames. It does not measure continuous interactive playback jitter or multilingual shaping parity.

## 6. Can it go from import to export without attaching intermediate analysis files?

Yes for the protected compatibility route. The test selected one audio file in the application. The normal workflow discovered its existing recognised sequence, artwork and stem. The native helper ran and the identity-scoped cache supplied E22-compatible internal timings without a user attachment step. The bundled Studio service also ran with the pilot disabled, switched all four modes, reopened a referenced project with identical timings and cached evidence, and exported a native video.

Fresh arbitrary-song sound-group export remains incomplete. The app can prepare and export ordinary highlighting when the projection is missing, invalid, stale or manually overridden. The acoustic cache stays outside the project schema and is resolved again on reopen. A worker interruption left no result in the cancellation fixture, and a fresh run and its cached replay agreed exactly.

## 7. What remains unsuitable for production?

Fresh E23 evidence cannot yet publish the E22 strict path. The current compatibility route uses exact research decisions on exact word clocks. Reassignment across changed lyrics or manually moved endpoints intentionally falls back. E16–E22 models and ownership have separate parity requirements. Use of private E9/E10 weights in the research pilot remains local. The app binary contains no research weight files.

All locally inventoried independently phone-labelled recordings had prior use. E22’s same-partition 15/15 at 30 ms remains the timing result, with no E23 prospective phone result. Automatic inference of sound identities during fireworks, yodelling, chants or processed doubles remains unvalidated. Lynn’s *Maybe One More* fireworks passage produced five onsets and four releases, substantial frication/renewal evidence, and tracked pitch from about 468 to 986 Hz. These are available to a future visor as unassigned evidence.

## 8. What should the next pass prioritise?

Prioritise the remaining native E16–E22 candidate, identity and strict ownership path, with a sealed independent timing partition when new labels exist. Reuse the current app workflow and rendering contract. Focus the acoustic work on weak releases in tails and dense transitions, and verify that the same protected decisions survive. Visor animation and the Auto Director can consume the trajectory contract later.
