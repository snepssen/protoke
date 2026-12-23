# E17 · Acoustic occurrence ownership and temporal composition

E17 recovered 170 of 459 complete intervals with 388 selected proposals while preserving all 161 E15 additive matches. The exploratory sequence experiment reached 168 at 323 proposals and 175 at 349, four above the respective E16 comparisons. That experiment dropped 18 old matches at each quota against its corresponding E15 baseline. Use the protected path for follow-up research. Keep the sequence results as a comparison.

[Full interval, boundary, classification and retention tables](RESULTS.md) · Engineering handover and reproduction (not published)

## Frozen comparison

All methods use one-to-one pairing and require both sample endpoints within 30 ms of the same eligible interval. There are 459 eligible intervals from 563 reviewed annotations across seven recordings and 63 clips. Precision is complete matches divided by proposed complete spans. The rankings and sequence policies use identical per-clip budgets for each quota.

| Path | Proposals | Matches | Precision | Recall | Matches preserved against corresponding E15 baseline |
|---|---:|---:|---:|---:|---:|
| E13 greedy | 323 | 149 | 46.1% | 32.5% | 148/153 |
| E15 strict | 323 | 153 | 47.4% | 33.3% | 153/153 |
| E16 intact regions | 323 | 164 | 50.8% | 35.7% | 112/153 |
| E17 sequence | 323 | 168 | 52.0% | 36.6% | 135/153 |
| E15 additive | 349 | 161 | 46.1% | 35.1% | 161/161 |
| E16 intact regions | 349 | 171 | 49.0% | 37.3% | 119/161 |
| E17 sequence | 349 | 175 | 50.1% | 38.1% | 143/161 |
| E17 protected additions, 0.50 | 388 | 170 | 43.8% | 37.0% | 161/161 |
| E16 calibrated state | 497 | 219 | 44.1% | 47.7% | 130/161 |
| E17 independent ownership | 497 | 221 | 44.5% | 48.1% | 132/161 |
| E15 additive + E16 alternatives | 638 | 248 | 38.9% | 54.0% | 161/161 |
| E17 candidate pool | 2138 | 267 | 12.5% | 58.2% | 161/161 |

The seven requested frozen configurations reproduced their counts and matching results. The E16 cap was 227 at 323. E17 reached 233 at 323 and 239 at 349 when reference answers select from the full pool. This diagnostic applies the per-clip quotas to maximum bipartite matches and permits mutually exclusive candidates. Even this larger pool lacks compatible proposals for 192 eligible events without a quota. Restart proposals account for 12 additional matches in the unconstrained pool, 255 without those variants and 267 with them. Short spans of up to 80 ms account for 38 eligible references. E16 state and independently owned intervals each recovered 16, E17's full pool recovered 21 and the protected path recovered 15. The strong synthetic retrigger result did not carry over to short real intervals in the selected path.

## Independent ownership and selection

E17 reuses E13 onset/release evidence, E15 repaired intervals, and E16 coherence at five radii. Two logistic boundary models use short-window level change, decay, spectral envelope movement, frication, voicing, pitch variation and agreement with existing proposal times. Each proposed state interval retains its original span and up to three alternatives. The start and release can each move by up to 45 ms. A duration feature and local gap/overlap measures feed a separate logistic interval score. None of the decision features use lyrics, clip IDs, or reference coordinates at inference.

On complete spans at 30 ms, independent timing moved onset/release F1 from 0.720/0.662 to 0.721/0.667 and reduced median absolute errors from 6.92/7.98 to 5.65/6.48 ms. Start precision/recall were 0.745/0.698 and release precision/recall were 0.695/0.640. Ownership recovered two of 47 annotated overlaps, compared with zero for shared cuts, while contact recovery fell from 43 to 17 of 121. Merge/split flags fell from 30/48 to 29/41. Many neighbouring sounds really do share perceptual boundaries at this resolution. Endpoint independence without a model of *when* to share a boundary can create false gaps.

The E17 pool has 15 reference-overlap pairs for which two distinct and geometrically overlapping proposals exist. This pairwise diagnostic does not require the choices to be consistent with every other interval. Global minimum-error one-to-one timing assignment on the entire pool recovered just one overlapping relationship. The smaller E15+E16 pool recovered six. The protected 0.50 path recovered three, the same as E15 additive. The sequence path recovered one at each budget. Its 12 ms overlap allowance is deliberately restrictive. The per-clip signed-gap diagnostics retain each selected neighbouring relationship and the reference-overlap feasibility file records specific candidate pairs.

Protected additions reject substantial conflicts and keep the original E15 coordinates. A lower threshold trades review burden for extra coverage. Scores are logistic fits to 30 ms compatibility on labelled training examples. They should be treated as rankings under corpus shift.

| Threshold | Added proposals | Extra matches | Extra-match yield | Old matches lost |
|---|---:|---:|---:|---:|
| 0.80 | 1 | 0 | 0% | 0 |
| 0.70 | 6 | 0 | 0% | 0 |
| 0.60 | 20 | 5 | 25% | 0 |
| 0.50 | 39 | 9 | 23% | 0 |
| 0.40 | 55 | 13 | 24% | 0 |
| 0.30 | 74 | 18 | 24% | 0 |

For local reassignment, a candidate must conflict with exactly one baseline span, improve its learned score by the margin, and keep both endpoints within 55 ms of that span. The stricter margins also bar substantial overlap growth and further edits to immediate neighbours. At 323 proposals, margins 0.04, 0.12 and 0.20 scored 152, 153 and 154 with 3, 2 and 1 previously correct E15 strict references lost. At 349 they scored 159, 160 and 161 with 4, 3 and 2 E15 additive matches lost. These changes do not warrant automatic replacement. The exploratory sequence path sums interval utility under a fixed quota with a 0.10 preservation bonus. It retained 135/153 and 143/161 against E15, and gained 33 and 32. Against the higher-scoring E16 paths it dropped 31 correct references and gained 35 at each count. Per-recording and per-reference losses, exact removed spans by count and matched immediate-neighbour damage are in the appendix and private logs.

## Regressions and controls

| Clip | E15 additive | E16 state | E17 independent | E17 protected 0.50 | E17 protected 0.30 | E17 sequence at 349 |
|---|---:|---:|---:|---:|---:|---:|
| T01 repeated u | 5 | 0 | 0 | 5 | 5 | 5 |
| T02 fused token and weak release | 10 | 8 | 11 | 10 | 10 | 10 |
| T43 repeated da/duh | 11 | 20 | 20 | 11 | 15 | 11 |

All protected and budgeted E17 paths preserved T02's E15 “be” at [62760, 66360] samples. The alternatives include E16's [62400, 69120] and the independently owned 1300–1430 ms proposal. The same independent path locates a 1172.5–1295 ms region in the relevant part of “sentenceas”, against 1175–1300 for E16 and 1182.1–1290.7 in the listener reference. The raw ASR token and the contextual “sentence / has” split remain available. The split is supported by an acoustic interval plus text context. The sound itself can still have unknown identity. E17 did not rescore ASR or insert text into gaps.

On constructed digital repeats the adaptive branch recovered 129/147 repeat starts from 522 total attacks. E16 recovered 80 from 366, E16 short global spacing 105 from 454, and E13 116 from 429. The extra starts were proposed only inside existing spans or open flanks, at least 24 ms from their local anchors, with corroborated energy dip or broadband/attack evidence. On the 36 crossed controls the added starts occurred near the central step on all 18 interrupted signals and none of the uninterrupted signals. The combined stream still fired on two of 12 uninterrupted pitch steps, both inherited E16 cuts. The nine sustained synthetic controls had zero cuts.

On the real “Sloooooow” excerpt the adaptive branch added three cuts between 209 and 215 s at 212.678, 212.868 and 214.895 s. E16 had one original cut in that window. The secondary stronger-interruption check retained two of the three additions and 128 of the 129 digital repeat hits. The acoustic dips in this real sustain still need a separate renewal and modulation interpretation. Cached E16 state + adaptive additions were 40+0 for Single File scat/yodel, 6+0 and 48+7 for Maybe One More fireworks and repetitions, and 31+7 and 50+3 for the Poor Decision eeps and rhythmic objection/chop excerpts. These exploratory passage counts lack event-level truth. Pitch movements are stored separately and never initiate the new restart rule on their own.

## Classification and reliability

Conditional family performance is the frozen E16 value, 144/175 with supplied reference spans. Joint recovery using those same continuous family scores rose from 59/131 on E16 state to 61/131 with independent ownership. With abstention below 0.55 it rose from 49 to 52, with coverage rising from 38.9% to 41.2%. The protected path scored 50/131 forced and 45/131 selective. Full confusion matrices, unknown counts, and class-specific coverage are in the private benchmark. Selection remains independent of word and family labels.

A single annotator familiar with the lyrics listened at reduced speeds while viewing the waterfall. Visual anchoring and mixed label granularity remain possible. This is retrospective recording-held-out evaluation. Each upstream training observation for the E17 selector was regenerated from five recordings excluding the outer held-out song and the song being observed. Held-out inference uses the original frozen E13–E16 evidence. The score scale is fitted with fixed regularisation within each outer training partition. The named confidence thresholds and margins form a predeclared sweep. The sequence and stronger-interruption comparisons are secondary. No outer-song annotation enters any fit or coordinate choice. Unlabelled regions are omitted from endpoint negative training and do not provide negative span targets unless at least 65% of the span lies in certain coverage. Unclaimed regions in the timeline remain unknown.

## E18

Focus on whether two adjacent sounds share their boundary, have separate boundaries, or overlap. Score this relationship jointly with the individual onset and release preferences. Keep E15 immutable in the protected path. Give each unsupported interval a linked alternative that can later be accepted with neighbourhood evidence. Test whether more T43-like repeats can be recovered without losing any T01 matches. Use the real sustained-vowel errors as a regression alongside the constructed controls. Evaluate overlap and neighbour loss before raising automatic coverage. Accept the Swift evidence implementation as a parity reference for cached features. Continue chunked raw audio work only when its normalization and pitch context can be verified.
