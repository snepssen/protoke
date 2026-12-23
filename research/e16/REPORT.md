# E16 · Continuous acoustic state recognition

**Continue state modelling as a second source of acoustic evidence. Keep the existing timing path.** A compact network recovered intervals that peak pairing missed, including weak starts and strings of repeated syllables. It also swallowed closely spaced repetitions and imposed shared boundaries where sounds overlap. The strongest evidence is for better segmentation. Sound-family classification with supplied spans did not improve overall.

[Full scores and confusion matrices](RESULTS.md) · [Frozen protocol](PROTOCOL.md) · [Secondary ranking design](FOLLOWUP.md) · Reproduction and Sol handover (not published)

## What changed at the same proposal count

A hit requires both endpoints of one proposal within 30 ms of the same reference. One-to-one matching covers 459 certain, fully interior spans. Precision uses every complete proposal. Recall uses all 459 references.

| Path | Proposals | Hits | Precision | Recall | Joint hits of 131¹ |
|---|---:|---:|---:|---:|---:|
| E9 spectral novelty + greedy | 546 | 138 | 25.3% | 30.1% | 42 |
| E13 greedy | 323 | 149 | 46.1% | 32.5% | 42 |
| E14 selective | 363 | 156 | 43.0% | 34.0% | 46 |
| E15 strict | 323 | 153 | 47.4% | 33.3% | 44 |
| E15 additive | 349 | 161 | 46.1% | 35.1% | 46 |
| State, remove cuts | 323 | 137 | 42.4% | 29.8% | 33 |
| State, rank intact regions | 323 | **164** | **50.8%** | **35.7%** | **46** |
| State, rank intact regions | 349 | 171 | 49.0% | 37.3% | 47 |
| State, calibrated | 497 | 219 | 44.1% | 47.7% | 58 |
| State with explicit pitch | 504 | 201 | 39.9% | 43.8% | 52 |
| Hybrid with detector refinement | 493 | 181 | 36.7% | 39.4% | 49 |
| E15 additive plus state alternatives | 638 | 248 | 38.9% | 54.0% | 69 |

¹ Same E13 classifier applied to matched automatic spans across all rows. With the new continuous classifier the calibrated state score is 59. Joint hits require correct family and both times. The 638 proposals form a pool with conflicting interpretations.

The predeclared count reduction removed cuts and joined otherwise correct neighbours. It lost to E15. The exploratory follow-up ranked intact regions by weaker endpoint evidence plus 0.18 times interior 15 ms coherence. It prioritised natural regions and filled shortfalls from the budget sweep. Ranking the whole pool together scored just 103 at 323. Every clip had the corresponding E13 or E15 additive quota, including clips with zero quota. These quotas depend on old detector output and apply only to the comparative test.

Intact ranking at 323 gained 52 and lost 41 against E15 strict. Four recordings improved and three declined. Nine of the net eleven gains came from Say It While It's Warm. At 349 it gained 52 and lost 42 against E15 additive. These exploratory gains need a new test. For preservation, appending alternatives more than 30 ms away in at least one endpoint retained all 161 E15 additive matches, including all 149 E13 and 153 strict matches. It added 87 hits on 289 proposals. Competing spans remain selectable. Treating every candidate as a performed sound would overcount.

The reference-assisted state pool reached 227 at 323 versus E15's reported 213. E16 permits conflicting cuts in its union and caps maximum bipartite matches per clip. E15 used a different guarded pool. Neither diagnostic is deployable or an absolute ceiling. The 63-hit gap from 164 to 227 shows selection still matters. The 96 unfilled potential hits below 323 include both candidate and per-clip quota limitations.

## What the model learned

The 63 clips span 151.2 s from seven recordings, with 563 reviewed intervals and about 130.19 s labelled. The lyric author listened at 0.25× and 0.5× while inspecting the waterfall. These are medium-to-high-confidence perceptual references. A single listener, possible visual anchoring, shorthand of varying granularity and previous use of these recordings all limit inference. The three flagged intervals are excluded from supervision and scoring. Source labels, alternatives, overlaps and sample coordinates remain in the original export and master layer.

Each outer fold withholds one recording. The next recording in sorted circular order validates on models trained on the other five. Select spacing and threshold by inner complete-span F1, then refit on six. All comparisons retain their own results. No held-out annotation selects its best path. Prior E9 observations are frozen. Clip-local level normalisation uses the observed signal. Learned scaling, projections, attribute classifiers and networks use training recordings only. The validation set is one song per fold. Variability and retrospective design preclude a generalisation claim.

- E9 contributes 5.5 ms transients and band contrasts, 22 ms mel shape and changes, 44 ms cepstral shape, plus voicing at ~2.5 ms hops. The long window stabilises resonance. The short window exposes dips and bursts. The 20-band envelope cannot reliably resolve individual formants or harmonics. No display interpolation contributes evidence.
- A four-layer dilated convolution predicts whether the same heard occurrence extends at least 6, 15, 30, 50 and 90 ms on both sides. A frame can be covered by any certain span. Uncovered frames carry no loss. Long syllables provide continuity supervision without phonetic frame labels. This can hide internal articulations. A weighted loss of coherence, gated by nearby level and smoothed, produces change peaks. Only consecutive peaks close a region. The model learns passage interiors from annotated distances, so this is weak temporal supervision, not unsupervised discovery of phonemes.
- Level alone recovered 120/464, short contrasts 157/819, envelope displacement 148/938 and combined displacement 172/865. An unlabelled slow-feature projection learned ten low-displacement directions at 20 ms lag from training audio, including gaps, and recovered 133/533. Discrete family changes recovered 82/390 versus 114/435 from continuous scores. Family constancy often survives a restart. The explicit continuity target mattered more than a change of class.
- The independent state model omits F0 and F0 derivatives. Spectra still carry pitch. A parallel model includes them. The hybrid mixes 72% state change with 28% frozen E9 attack/release support and refines each side within eight hops. It recovered a few more weak starts but fewer total spans. E13 and E15 remain independent comparators and sources of alternative boundaries.

## Timing, ownership and blind spots

At 30 ms the calibrated state model found 390/510 starts and 346/506 ends. Start precision/recall/F1 were 72.9/76.5/74.6%, end scores 66.3/68.4/67.3%. E13 F1 was 68.3/62.0% and E15 strict 68.3/62.6%. Precision fell on both edges. Matched state errors at median/P90/P95 were 6.9/17.9/22.1 ms for starts and 7.8/20.0/24.5 ms for ends. E13 medians were 5.3 and 6.8 ms. Additional recall came with less precise matched timing.

The inherited edge mask ignores unmatched proposals outside certain coverage. Charging all 21 such starts and 34 ends reduces state F1 to 73.2/65.2%. See RESULTS.md for five tolerances, missing counts and sensitivity. Edge scores include open flanks. E13 has 96 unmatched attacks and 126 unused releases, E15 strict 96 and 134. State has 59 open starts and 59 open releases, four clips with no cuts and six with no complete region. A shared cut contributes to both endpoint evaluations. Comparing endpoint F1 alone would miss pairing failures.

State recovered 27/126 intervals lacking an E9 novelty start within 30 ms against E15 strict's 11. Of 42 weak starts it recovered 22 versus 17. Here weakness means the first 20 ms averaged at least 6 dB below pooled flanking 40 ms windows on the relative level grid. This is a proxy for energy contrast. T15's “f” was 10.6 dB weaker, with 33440–37840 proposed against 33811–37878 at 44.1 kHz. T02's “ten” was 8.5 dB weaker and recovered within 7 ms on both sides.

Using E14 coverage rules, state reduced merge flags from 47 to 30 and raised split flags from 15 to 48 against E15 strict. A merge covers at least 60% of each of two disjoint references. A split reverses this and requires each part cover at least 20% of the reference. Contact within 3 ms improved from 15 to 43 of 121 pairs. Exact shared cuts cannot represent overlap. State recovered 0/47 overlapping relationships, hybrid 1, E15 additive 3 and the alternative pool 6. Contact and overlap can coincide near a boundary. A candidate pool can also trigger conflicting merge and split flags.

## Identity and rare sounds

On 175 conservative literal cues the E13 classifier scored 145, the new centre classifiers 144, pooled combined features 144, envelope 141, short features 136, context contrasts 140 and pitch-relative harmonics alone 65. The harmonic proxy samples the broad mel envelope at multiples of F0 and loses unvoiced detail. Context compares smoothed local evidence with ±40 ms neighbours. Neither this contrast nor higher feature count solved rare-class recognition.

The five independent forests saw four central samples per cue, with only 8–11 nasal and 11–14 closure examples per training fold. They called all 11 nasals vowels and 9 of 15 closures noise. The remaining closures yielded five vowels and one hit. Accepting only scores ≥0.55 retained 130 correct of 148 decisions with 27 abstentions. In joint testing 65/131 had a matched state span, 59 were correct at forced choice, and 49 were correct with 14 abstentions. No nasal or closure was jointly correct with that classifier. Of 497 automatic regions, 109 retained unknown identity.

A secondary equal-prior shrinkage discriminant on envelope statistics recovered 8/11 nasals at 40% precision but only 68/89 vowels. On E13 features it recovered 8/15 closures at 47% precision and 5/11 nasals. Overall scores fell to 133 and 140. This suggests class frequency and decision costs contribute. Errors on supplied spans rule out segmentation as the sole cause. Mixed shorthand, coarticulation and pitch/timbre remain confounded. These small counts do not establish which individual stops or nasals are recognisable.

External transfer stayed separate. For the first ten seconds of MPUR and JTAN in each E9 test mode, broad mapped labels yielded 46/70 in singing and 61/96 in reading. No nasal or closure was recovered among 9+11 singing and 16+13 reading examples. Voice Forge probe token windows yielded 17/24, including 1/2 closures and 0/3 nasals. Synthesiser token durations are weak timing proxies. No external label trained the E16 classifiers.

## Pitch, repetition and sustained performance

The independent pitch trace measures voiced change over ~60 ms. The family trace measures changes in smoothed attribute scores. Renewal is a candidate from coherence, never a rule triggered by F0 alone. External diagnostics refit on all seven recordings with median fold settings of 68 ms and 0.32. These tests are separate from recording-held-out results.

- Across 36 crossed controls all three temporal models detected 18/18 interruptions, including all six at unchanged pitch. State and hybrid fired on 2/12 uninterrupted pitch steps, both upward. The pitch-input model fired on none. All rejected six unchanged continuous controls. The separate pitch trace detected all 24 changes and zero of 12 unchanged cases at one semitone. Omitting F0 improved aggregate segmentation while including it helped this control.
- On nine sustained synthetic controls state and pitch-input made zero cuts. E13 and hybrid fired once each on echo. On 147 digital repeats, E13 detected 116, state 80, pitch-input 72 and hybrid 77. A secondary 24 ms minimum spacing raised state to 105 with 454 total starts versus 366 originally. Effects, short copies and 46 ms spacing expose a duration bias. Spacing explains only part of the deficit.
- On the 32 literal adjacent-repeat starts, state recovered 26, hybrid 28, E13 24 and the pool 29. T43 improved from 10 E13 to 20 state complete matches across “da/duh”. T01 fell from five to zero. State joined multiple “u” sounds into 57.5–415, 415–775 and 775–2140 ms. Hybrid retained five. Similar spectra support multiple interpretations.
- Verdict Garbage's “Sloooooow” has six pitch-change peaks in 209–215 s and one state cut at 214.820 s, close to the tail. Pitch-input has zero, hybrid three. For Single File scat/yodelling, Maybe One More firework and modulated repetitions, Poor Decision eeps and rhythmic chops, state proposed 40, 6, 48, 31 and 50 cuts respectively. Separate pitch counts were 21, 2, 4, 1 and 3. These are diagnostic counts without event-level truth. Ten spectral charts and sample traces are in the private run.

## Linguistic reconstruction after acoustic scoring

The unchanged local CTC and lyric passage search use occurrence links as weak support. Repeats and possible fragments are protected. Eight possible skips remain unresolved, 82 occurrences lack a token link and 44 tokens lack support across 63 clips. Two repeat and one fragment flags are hypotheses. Reduced forms retain the ASR string alongside contextual alternatives. No word is inserted solely to fill a gap.

Across 24 phrase probes, ordered word overlap rose from 133/164 raw to 139 with sheet context. Requiring acoustic support also scored 139. Trying both plausible fused splits gave 141 and raised complete phrases from 11 to 12, with two more output tokens. This exploratory result includes the contextual alternatives “worn out” and “sentence has”. It provides no evidence of improved lexical identity over the prior split mechanism.

In T02, “sentenceas” spans 880–1260 ms in the CTC emissions. The character prior predicts an internal cut near 1156 ms. The listener marked “has” at 1182.1–1290.7, E13 at 1175–1292.5 and state at 1175–1300. The independent state occurrence supports segmentation and abstains on family. Its label remains unknown. The following “be” is 1300–1440 against 1308.9–1383.2. E15's 1307.5–1382.5 survives byte-for-byte in the combined pool. The regression explicitly checks this failure and preservation.

For the user-confirmed repeat of the final invented-language chant line, a 25 ms pooled family and coherence template over E10's estimated last line finds 305.35–308.35 s in a subsequent sliding search. Mean absolute difference is 0.149 versus a candidate median of 0.196. The reference line timing is approximate and the search assumes fixed duration. Keep the repeat time unresolved. A low-distance window cannot prove line identity.

## Decision for E17

Investigate separate, duration-aware ownership of the left and right sides of a state change. Start with immutable E15 spans and an optional state layer. Learn to choose intact additions and abstain on conflicting replacements using training-fold evidence for expected gain and neighbour loss. Let a sustained region contain short restart hypotheses, with F0 tracked separately. Evaluate risk versus coverage at fixed quotas and as additions. Require explicit losses per recording, T01 and T43 together, T02 release preservation, digital repeats and genuine overlap before considering replacement. Keep rare-family scores as alternatives until their precision improves. No production timing, rendering, preset, manual edit or facial logic changed.
