# Protoke E12 · Acoustic ownership

**Ship the native seek fix. Keep automatic timing and group highlighting off.** The adaptive selector cleared the workload target on both partitions. It moved 32 good boundaries outside 100 ms and introduced two release errors above 200 ms. An inferred duration estimate performed better on workload and worse on severe regressions. There is no independent confirmation.

## Reference and scope

Verified the qualified checkout at 98d10f8 and E11 application revision 13d2db7. E12 branches from E11's completed research checkpoint e5a91bb. The packaged build records 7b00e49 and includes the separate native fix f4bc00d. Further changes are research and documentation only. E9 production, E10 and E11 manifests passed. Before selector work, the E10 replay and all five E11 comparisons matched by parsed value, including edges, groups, links, words and proposals.

Eight previously evaluated 75-second E3 excerpts contain 1,726 references, 1,616 native hypotheses and 1,570 matched identities. Whole songs 01–05 provided development folds and threshold selection. The frozen selector scored 06–08. The development result includes selection bias. Many retrospective annotations originated from prefill. Among matches only 22 development and 73 evaluation words lacked prefill. No fresh human reference set was found in the evaluated material. Corrections estimate effort from the established scorer. No editing-time study took place.

## Word timing

Errors are absolute milliseconds on matched identities. Percentages include misses in the reference denominator. Matched coverage stayed at 91.0%. The machine-readable tables include precision, recall and counts at each tolerance.

| Path | Median / P90 / P95 | 10 | 20 | 30 | 50 | 100 ms |
|---|---|---:|---:|---:|---:|---:|
| Native start | 36.25 / 95.73 / 117.33 | 12.5 | 25.7 | 38.0 | 59.3 | 82.8 |
| Adaptive start | 35.60 / 94.21 / 119.51 | 13.6 | 26.7 | 39.0 | 60.5 | 83.1 |
| Native end | 50.75 / 155.54 / 233.68 | 9.5 | 19.1 | 28.2 | 44.8 | 68.6 |
| Adaptive end | 39.35 / 142.76 / 205.26 | 14.8 | 27.2 | 37.5 | 53.8 | 73.2 |

At 100 ms, precision went from 88.4% to 88.7% on starts and 73.3% to 78.2% on ends. Start P95 worsened. Release P95 improved from 233.76 to 197.25 ms on development and 230.55 to 206.73 ms on evaluation.

| Estimated word fixes at 100 ms | Development | Evaluation |
|---|---:|---:|
| Production / E11 gated / unrestricted | 399 / 399 / 466 | 242 / 240 / 276 |
| E12 adaptive | 368 (−7.8%) | 200 (−17.4%) |
| Starts only / ends only | 397 / 370 | 243 / 202 |
| No prior protection / nearest candidate control | 373 / 413 | 202 / 250 |
| No neighbour pull / reduced continuity features | 369 / 369 | 199 / 203 |
| Omit source features / omit local template features | 371 / 370 | 196 / 200 |
| Blend template position / inferred shift alone | 367 / 312 | 201 / 162 |

The candidate ranking still uses source contrast and continuity in the feature-removal tests. These isolate contributions to the trees. The inferred-only path produced four new evaluation errors over 200 ms, including one onset. The adaptive path reduced total fixes at 200 ms from 195 to 184 and 90 to 83. Neither introduced a new error above 500 ms.

| Previously correct boundaries lost | 10 | 20 | 30 | 50 | 100 | 200 | 500 ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| Development starts | 3 | 12 | 12 | 6 | 1 | 0 | 0 |
| Development ends | 28 | 34 | 43 | 38 | 19 | 0 | 0 |
| Evaluation starts | 5 | 4 | 5 | 5 | 3 | 0 | 0 |
| Evaluation ends | 10 | 22 | 20 | 19 | 9 | 2 | 0 |

Damage follows the original matches. See damage.json for every crossing. Both new 200 ms losses are in Single File. “knuckle” moved from 125 to 225 ms error and “buckle” from 56 to 242 ms. The latter was already accurate within 100 ms. Of 1,547 protected edges none moved. There were 978 unresolved edges and 707 proposals, including 116 starts. Protection can itself be mistaken.

## What owns a release?

Separate tree ensembles estimate identity match, prior reliability at 30 and 100 ms, and signed shift from local context, opposite and neighbouring anchors, physical change, continuity, source balance and weak spelling hints. A low identity score abstains. Either side can stay fixed while its partner moves. A 45 ms duration guard applies within a word. The search permits contact and overlap. The estimated shift guides a search among supported changes. There is no F0 endpoint rule.

- In 398 evaluation matches with at least 30 ms of backing-lane activity, the selector recovered 33 releases at 100 ms and lost four. This proxy includes doubles and possible leakage. It cannot establish independent singer identity. Among 73 non-prefilled matches only five ends recovered and two regressed.
- Evaluation endings within 100 ms rose from 133 to 150 for stop hints, 64 to 68 nasal, 64 to 70 fricative and 145 to 166 vowel. Development fricatives lost six hits at 30 ms. The labels come from spelling and are unreliable for silent letters, invented languages and ambiguous consonants.
- A level drop in the next 400 ms appeared for 155 matched evaluation ends. Its median error was 158.6 ms against 34.7 ms for adaptive estimates on the same subset. Sustained direct energy, a breath, stem residue and delayed energy can all outlast the articulation. Echo end remains unknown.
- In 565 adjacent matched pairs with reference edges within 150 ms, 55 overlapped and 20 touched exactly. Using the next native onset as the preceding end gave 505 hits at 100 ms, against 434 native and 480 adaptive ends. This subset depends on the references. A deployable method needs to predict contact first.
- Immutable within-song peers exclude self and never ingest suggested edits. Fingerprints resample duration and normalise energy, tilt and harmonic context. Only 724 of 3,232 endpoints had a peer. Explicit template blending gave no consistent benefit. Register change, timbre and distortion remain unresolved.

## Sound identity and continuity

Replayed E11 adaptive detection on the additional annotated singers reached 84.2% precision and 69.2% recall on attacks, 85.9% and 69.6% on releases within 30 ms. It missed 288 and 283 respectively. Median error among matched attacks was 4.01 ms. This says little about complete alignment. False long-vowel splits were 47/113 E9, 15/113 E10 and 16/113 adaptive. Missed voiced junctions were 147, 193 and 175 of 378. Voice Forge digital retrigger recall at 10 ms was 75.5%, 69.4% and 75.5%.

Correct spelling plus both edges within 30 ms on additional singers follows below. The upper bound picks a whole E9, E10 or E11 path per word after seeing the answers.

| Initial condition | E9 | E10 | E11 | E12 trust | Strict agreement | Unavailable upper bound |
|---|---:|---:|---:|---:|---:|---:|
| Correct edges, 51 groups | 45 | 47 | 41 | 40 | 18 | 49 |
| Both 40 ms late, 51 | 11 | 3 | 34 | 34 | 0 | 34 |
| First internal landmark masked, 49 | 22 | 33 | 30 | 29 | 2 | 37 |
| Recognised edges, 51 | 13 | 11 | 22 | 22 | 1 | 24 |

Uniform, pronunciation-weighted, learned-duration and bidirectional snapping paths attained 13/20/22/23 hits with correct anchors and 4/8/6/14 with recognised anchors. Forward and backward scans gave the same hit totals here. These remain inferred. The strict regional selector requires a reliable lattice and E9 agreement. It achieved 18/18 at 35% proposal coverage with ideal boundaries and 1/2 at 4% coverage with recognised ones. E11's selector got 10 correct with recognised edges. The 95% precision at half coverage requirement fails. The restricted natural-singing lexicon cannot validate multilingual or arbitrary spelling. Existing alternative spellings and missing groups remain available.

Moving only the start to the second group recovered the true initial group in 2/25 cases with either E11 or E12 trust. After muting those initial samples and keeping the spelling, E12 trust still claimed 16 first groups and correctly timed only 7/26 later groups. Strict selection abstained throughout. This separate deletion test can introduce artificial cut edges.

## Repetition and expression

The E11 combined detector overlapped 8/16 annotated runs from 237 detections, 219 off reference. The hierarchical pass also found eight, with 25 detections, 15 off reference, five on sustains and one exact count. Fragment-only found three, recognised words and phrases seven. Median reference boundary error worsened from 143 to 253 ms. Sparse labels limit false-positive estimates. An attenuated echo and an intentionally quieter retrigger had identical PCM and received the same possible-echo flag. The modulated-copy probe assumes identity at known cuts. No automatic insertions are warranted.

The 48 kHz controls found an attack near all five nonzero gaps at 30 ms, including 2 ms, and no internal attack at the unbroken junction. Extra attacks appeared at releases. A fricative beginning 40 ms before voicing ended was missed within 30 ms. A pure-tone rule using shared V2 channels found the quiet whistle at 2.84–4.15 s despite zero vocal events. It also activated on the 940 Hz instrumental decoy. Hum had two events, frication one, plosive and breath zero. Keep the uncertain tone unnamed.

Review.html provides 33 curated decisions with three audio lanes and 27 playback choices. The seven Maybe One More passages include fireworks, pseudo-Polish, retriggers and rest. Foreground protection can obscure the visor, so each also has a separate layer view. Other films cover Single File scat and dense lyrics, the repeated Futhárdás line, Verdict Garbage's sustained vowel, Poor Decision's eeps, chops and objections, two Birthday clips, O Come, Save Me counter-lines, natural singing, Voice Forge and the lab. These check expression. They do not confirm exact chant timing or vocal identity.

## Runtime and qualification

On M1, separate empty caches with the same transcript and model gave the following results. This is the bundled acoustic helper without ASR. Concurrent workloads make single-run times directional.

| Window / context per side | Wall / music seconds | Peak RSS | Words / events |
|---|---:|---:|---:|
| 30 / 2 s | 125.02 / 119.80 | 3.73 GiB | 251 / 292 |
| 16 / 4 s | 137.59 / 131.98 | 1.95 GiB | 254 / 294 |

Standard reproduced the frozen cold words, channels, events and repetitions. Across 12,168 frames argmax agreement was 95.67%, falling to 66.88% on the nonblank union. Mean total variation was .0512. Within 0.5 s of short-window seams nonblank agreement was 65.3%, against 67.2% away from both seam sets. At 50 ms tolerance 18 starts and 17 ends lacked counterparts in low mode, with 20 and 19 extra. Six missing starts and five missing ends were near low seams, with two extra of each. These are differences from standard. They cannot establish actual duplicate performances. The separately processed 135–210 s reference section had 135 identity matches and 134 estimated fixes in each mode, zero scorer duplicates. Start median changed from 37.0 to 40.1 ms. End median stayed 74.8 ms. Keep the current memory policy.

The packaged Studio service used the actual saved For posting dials, Matrix 54 columns, upper placement, 0.43 scale, glow and director seed 11. The +0.42 skew raises anatomical left. The saved collection hash stayed unchanged. All 212 display words, evidence, source words, generated timeline and visor and lyric scripts matched E11 after reopening. Eye geometry, rest, illumination, lyric-first motion and infinity path code are unchanged. Export took 99.06 s for 14,603 frames at 1080p60. Reopen preparation took 6.82 s.

Frame 1799 originally differed by 377 RGB pixels, maximum channel error 87. Text alone reproduced it. Removing motion routes eliminated it. Fractional translation let linear filtering reach neighbouring mask data in the reusable Metal atlas. Clamping to each slot's texel centres eliminated differences at all eight sampled positions in both packaged full and text-only tests. All 135 sampled isolated visor comparisons matched before encoding. This covers the tested seeks only.

Native M1 checks passed 31 Swift tests, one Rust test, nine E9 and five E10 tests. Python release ran 291 with one skip. Native cancellation, fallback, protected artwork, portable GPU rendering on Metal, moved-project restoration with manual and untimed words, and browser playback passed. The app ran through its packaged service. Manual SwiftUI operation and other operating systems were not exercised.

**Next experiment.** Blindly annotate contact, overlap, final consonant, energy decay, echo and genuinely absent initials on new performances. Compare a joint adjacent-word model against inferred-only shifts and untouched priors with a fixed loss budget per side. Require explicit evidence for missing versus delayed starts before revisiting sound-group highlighting.
