# Protoke E11 · Acoustic timing and Matrix articulation

17 December 2026 · Local M1 evaluation · Application 13d2db7

**Keep automatic timing changes off.** The adaptive detector recovers some missed boundaries. Local alignment helps most when the input word is misplaced. Both can damage reliable material. The usable changes are the shared review projection, direct return to the saved expression, improved held vowel poses and the optional **Follow acoustic events** control. This build remains a local evaluation candidate.

## What changed

Recognise Lyrics retains the production ASR, native music fusion and editable performance. Studio prepares one in-memory [projection](EVIDENCE.md) of cached V2 channels before generating the face. The review response exposes source identities, event count, occurrences and sample spans. Original words, inferred additions, references, manual timing and display stay separate. No learned E9–E11 detector, new model files, private assets or research dependencies enter production. The application still needs its existing Python service, FFmpeg and separately managed components. The app bundle is approximately 75 MiB and locally ad hoc signed.

The visor prioritises supported lyric phones and spelling, holds longer articulation, and retains 22% of the selected tilt in active poses. It blends directly back to the full custom mouth. Unvoiced gestures and short gaps can remain articulated. When opted in, unmatched passages use vocal events and broad spectral shapes. Pitch bends and centroid changes modify the pose without naming a new phoneme. Activity, contour stability and attack accents separately control smoothed light and glow. Brightness changes by at most one of 24 levels per pose step. Reduced motion disables head motion and the added light envelope. This is a bounded visual control, without independent photosensitivity qualification. Director beats and stem energy control the existing head path. Without those channels the original tempo path remains.

The exact saved **For posting** dials came from the live preset store. The fixture used Matrix, 54 columns, cyan glow, motion 1.7 and the upper placement at scale 0.43 for Studio. Style and placement are test choices. The saved mouth skew is +0.42. Its resting outline has screen-left y 137.35 and screen-right y 69.51. The smaller y is higher, on the character's anatomical left. The saved collection hash matched before and after the launches. The old negative-skew stress fixture alone would not have established the direction.

## Reproduction and acoustic gates

The branch starts at E10 daa624f. The qualified worktree remains at 98d10f8. E10 detector groups, alignment and coverage replayed exactly before the E11 changes. A second E11 run reproduced edges, links, groups, words and proposals by JSON value. This is a retrospective comparison on previously examined material. No new blind test or independent confirmation was available.

### Natural singing on the additional E10 singers

Each edge column gives precision / recall in percent, with independent one-to-one matching within 30 ms. There are 935 onsets, 930 releases, 113 long vowels, 35 long diphthongs and 378 voiced junctions.

| Detector | Onsets | Releases | Vowel splits | Diphthong splits | Missed voiced junctions |
|---|---:|---:|---:|---:|---:|
| Original deterministic | 67.5 / 59.6 | 65.5 / 58.5 | 9 | 6 | 245 |
| E9 direct | 76.9 / 72.2 | 77.9 / 73.5 | 47 | 15 | 147 |
| Guard | 85.0 / 65.7 | 86.8 / 66.6 | 26 | 12 | 211 |
| E10 continuity | 87.3 / 66.2 | 88.7 / 65.7 | 15 | 6 | 193 |
| Fixed blend | 83.9 / 68.2 | 84.2 / 68.8 | 23 | 8 | 175 |
| E11 adaptive | 84.2 / 69.2 | 85.9 / 69.6 | 16 | 6 | 175 |

Matched onset median inside the 30 ms window moved from 4.29 ms direct to 4.01 ms E10 and 4.01 ms adaptive. E10 still missed 316 onsets and adaptive missed 288. This conditional median cannot measure phoneme alignment. Adaptive relief uses local envelope change, energy dips, transition contrast and low continuity. It recovered 18 of 46 lost junctions, short of the required 23. On the earlier singers it recovered 13 of 21 and kept 4/29 false splits. Stop onset recovery was 99/140 on the additional singers, compared with 94 E10 and 103 direct. Stops proxy closures.

### Timing distributions and end-to-end coverage

Errors in ms appear as median / P90 / P95 for matched material. Last five columns are percentages of all reference edges within each tolerance, including misses. Acoustic percentiles use a 100 ms matching window and each tolerance is rematched independently. Identity-based word and group errors have no 100 ms cap.

| Series | Matched / reference | Errors | 10 | 20 | 30 | 50 | 100 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Adaptive attack | 700/935 | 4.54 / 25.92 / 38.63 | 57.2 | 65.5 | 69.2 | 72.2 | 74.9 |
| Adaptive release | 694/930 | 4.75 / 25.52 / 37.44 | 55.7 | 64.8 | 69.6 | 72.0 | 74.6 |
| Native word start | 1570/1726 | 36.25 / 95.73 / 117.33 | 12.5 | 25.7 | 38.0 | 59.3 | 82.8 |
| Native word end | 1570/1726 | 50.75 / 155.54 / 233.68 | 9.5 | 19.1 | 28.2 | 44.8 | 68.6 |
| Gated word start | 1570/1726 | 36.25 / 95.73 / 117.33 | 12.7 | 25.7 | 38.1 | 59.3 | 82.8 |
| Gated word end | 1570/1726 | 50.55 / 157.99 / 233.68 | 10.4 | 19.9 | 28.6 | 44.9 | 68.7 |
| Local group start, recognised prior | 40/51 | 7.69 / 191.90 / 233.01 | 45.1 | 47.1 | 49.0 | 49.0 | 51.0 |
| Local group end, recognised prior | 40/51 | 6.02 / 365.87 / 633.75 | 43.1 | 47.1 | 51.0 | 51.0 | 51.0 |
| Selected group start | 12/51 | 4.95 / 26.57 / 38.55 | 19.6 | 19.6 | 21.6 | 21.6 | 23.5 |
| Selected group end | 12/51 | 3.47 / 26.48 / 300.77 | 19.6 | 19.6 | 21.6 | 21.6 | 21.6 |

The machine-readable benchmark includes subgroup, ablation, precision, recall and count tables. Under attack and release use independentMatches for tolerance-specific detection. The within table follows the fixed 100 ms pairings, which can differ in crowded passages.

### Local recovery and corrections

The local search examines each outer edge independently within 100 ms and reuses the E10 forward and reverse lattice. A missing group next to a long neighbour may use a nearby spectral maximum around an interpolated split. Both groups are then marked inferred and excluded from selection. Skips and unknowns remain possible.

| Correct spelling and both boundaries within 30 ms | E9 | E10 anchors | Local | Selected |
|---|---:|---:|---:|---:|
| Correct outer word, 51 groups | 45 | 47 | 41 | 20 |
| Both edges 40 ms late, 51 | 11 | 3 | 34 | 13 |
| First internal landmark masked, 49 | 22 | 33 | 30 | 2 |
| Recognised word, 51 | 13 | 11 | 22 | 10 |

The shifted test reduced consecutive failures from 22 to 5 affected words. Missing first landmarks still favour E10. On actual recognised words the selected subset reaches 10/12 precision and 12/51 coverage, below 95% and half coverage. Local recovery lost two previously correct E9 groups here and eight under correct outer bounds. The small selected spelling inventory limits generalisation. Earlier singers scored 14/14 selected on actual words with only 14/90 coverage.

Eight 75-second E3 windows contain 1,616 native hypotheses. The estimated 100 ms word fixes for development / evaluation went from 399 / 242 to 399 / 240 with a gate, or 466 / 276 with unrestricted snapping. At 200 ms totals were 285, 285 and 296 respectively. The gate moved 29 starts and 53 ends and broke one previously correct start at 100 ms. Unrestricted snapping broke 95 starts and 83 ends. These are correction counts from the existing scorer, not time saved by editors. The required 5% reduction on both partitions failed. No speculative candidate was applied.

### Retriggers and repetitions

At 10 ms, Voice Forge digital repeat recall was 75.5% direct, 69.4% E10 and 75.5% adaptive. Both edges of a constructed gap were found in 174, 158 and 172 of 252 cases. Read speech onset/release F1 was .632/.687 adaptive against .631/.690 direct. Two of eleven sustained controls still split, the leaking warble and echo. Clean pitch slides and vibrato survived.

Neighbouring attacks were compared by temporal spacing, spectral and harmonic similarity, waveform correlation, existing embeddings, continuity and nearby recognised words. Of 16 annotated real runs, direct overlapped 7 with 340 detections, embeddings 6 with 14 and combined 8 with 237. Combined got two repeat counts exactly right, placed 219 detections off reference and 14 on sustains. Sparse annotations prevent treating every off-reference result as a proven false positive. This is unsuitable for automatic transcription or a review queue. Longer repeated phrases still rely on the existing performance reconstruction.

## Native execution and fidelity

Same 243.3713125 s Maybe One More master, lead, artwork, text, creative seed 11, Lovely high settings, native Metal and H.264 hardware output at 1920 × 1080 and 60 fps. Timings are single-machine observations. The differences do not establish a speedup.

| Measurement | Qualified | E11 |
|---|---:|---:|
| Prepare with existing music posteriors, s | 15.32 | 17.34 |
| Prepare preview recipe, s | 5.28 | 4.80 |
| Export full track, s | 98.96 | 98.05 |
| Raw preview throughput, frames/s | 131.22 | 138.63 |
| Frame ms, median / P90 / P95 / P99 | 7.47 / 8.22 / 8.52 / 9.10 | 7.33 / 7.87 / 8.09 / 8.51 |
| First raw frame, ms | 211.36 | 205.08 |
| Decoded vs raw mean absolute RGB error, 7 probes | 3.85 | 3.80 |

Throughput measures the first 1,800 raw Metal frames through a local pipe, excluding startup from the distribution. Display refresh and interactive UI latency were not measured. Both files have 14,603 frames. Video and audio end at 243.371667 and 243.371292 seconds, a 0.375 ms difference.

The cold bundled acoustic pass alone, with an existing transcript and empty posterior cache, took 107.79 s including 104.44 s music inference. Peak process RSS was 4,553,375,744 bytes. This excludes ASR and is not whole-app peak memory. Words, events, channels, repetitions and sample rate matched the warm pass exactly. Model and vocabulary occupy 587,467,302 bytes. Posteriors cost 22,413,456 bytes and V2 cost 2,537,997 bytes. An optional private JSON projection took 6,191,287 bytes. Projection construction without musical structure took 24.5 ms. The detector benchmark took 9.09 s with peak RSS 473,759,744 bytes.

A packaged trial changed seed 11 → 12 → 11 with unchanged evidence and cache timestamps, cancelled an export, then completed an export in the same session. Final relaunch took 5.82 s to prepare with recognition reuse. All 212 display words matched the qualified run. All 292 events and the projection survived reopening. Preview and export generated byte-identical visor scripts, also unchanged after relaunch. The baseline and candidate used identical non-visor layers and asset bytes.

- All 244 out-of-order raw visor comparisons across 36 renders matched. Full-composition seek checks matched 7/8 in each build. At frame 1799 the same 377 pixels differed in the subtitle area, x 743–1165 and y 872–939, maximum channel error 87, full-frame mean 0.00464. This remains open in both renderers. No global pixel-perfect claim.
- At seven full-song timestamps every raw pixel outside the visor test rectangle was unchanged. Protected artwork at 62 s sampled 436,795 pixels. Mean temporal error was 0.00021 and static reference error 0.00175. Existing foreground protection can cover parts of the visor. The inspector lets the user isolate that layer without changing production compositing.
- The private reviewer exercised playback, pause and three out-of-order seeks on all 18 pairs in Chrome. The five full-song passages use the actual Studio outputs and extracted visor layers. Thirteen isolated controls use matched 110 BPM comparisons with the qualified vocal envelope and E11 native observations. Their word sources are E8 hypotheses, fixture words or empty. They demonstrate animation, without validating transcription.
- Single File includes dense words and the 58.8–63.8 s scat. Maybe One More includes instrumental rest, lyrics, fireworks, repeats and the final grin. The Courtesy Forecast includes the confirmed repeated Futhárdás line without inventing exact timing. Verdict Garbage retains the extended vowel. Poor Decision includes eeps, chops and layered objections. Two cached Karubi Birthday stems cover echo, interruptions and stuttering. O Come, Save Me has independent lead and backing evidence. MCUR singing and Voice Forge speech provide controls. The synthetic hum produces low-resonance activity. The synthetic whistle is missed. Laughter, squeaks and other effects have no validated class labels.
- Native Swift tests passed 31, Rust passed 1, Python ran 291 with one skip. Native hardware export, cancellation, FFmpeg fallback, automation, lyric-free export and moved-project restoration passed. Two stale native smoke assertions were updated to the existing qualified geometry and Shuffle fallback message. Portable wgpu ran on the M1 Metal adapter, with 60 frame-rate and five reverse-seek matches. No new Linux, Windows, cross-compiled or simulated run is claimed. Native app tests used packaged service commands. Direct manual SwiftUI playback was not verified.

## E12 priorities

1. Measure uncertainty separately on word ends and starts. Protect high-support outer anchors and target the 233.68 ms P95 word-end tail. Require correction reductions on both groups before changing defaults.
2. Collect independent voiced-junction annotations, especially missing initial consonants, soft codas and repeated vowels. Require recovery of at least half the lost transitions without sacrificing the split reductions.
3. Test phrase and fragment retrieval against labelled echoes, sustained passages and concurrent backing singers. Measure review effort per minute. Include high, quiet whistles and the current leakage failures.
4. Isolate the shared subtitle seek discrepancy at frame 1799 and measure cold inference memory before adding models. Protoke already supplies native FFT and YIN channels. Stem Forge has compatible 16 kHz YIN at 10 ms hops for offline comparison. Media Preflight supplies loudness, peak and silence checks. Keep sample-clock interchange independent of libraries. No cross-repository migration or new weight redistribution was undertaken.
