# E14 • Joint acoustic segmentation and sound recognition

Selective recovery found **156 of 459 complete intervals** within 30 ms at both edges, compared with **149 for E13**. It gained 13 reference intervals and lost six. It made 40 more complete proposals, and precision fell from 46.1% to 43.0%. Keep this branch available as an alternative for finding missing edges. The results do not meet the threshold for automatic timing or highlighting. The largest useful change was recovering releases. A sequence optimiser with the original endpoints recovered one fewer interval than E13.

## Reference and replay

E13 checkpoints 9f78806, 3627e64, b407921 and 5c1f41f were verified in the original worktree. The cached E13 replay reproduced its result files and passed nine tests. The E14 run copies the E13 score file and its manifest into the SSD study. Both application checkouts were inspected. The main checkout's existing untracked onboarding file was left alone.

All 563 original intervals from 63 clips across seven recordings inform the experiment. They cover 130.19 of 151.2 seconds. They are medium-to-high-confidence perceptual references. The author heard the actual performances, used slower playback and consulted the waterfall. Single-listener familiarity and spectral anchoring may bias measured agreement. E14 is retrospective and holds out recordings during fitting. Each fold trains on six recordings and evaluates nine clips from the seventh. Three explicit uncertainty flags and clip-cut margins are excluded in the primary timing mask. The all-endpoint sensitivity includes each of the 563 starts and releases. An unlabelled region remains unknown.

The interval ranker uses fixed pre-E13 streams to train on candidate geometry, attack and release strength, spectral consistency, pitch, voicing, frication, energy decay, adaptive continuity and multiresolution observations. Time and spectral cues enter together. During evaluation it uses each fold's frozen E13 predictions. It has no lyric or word-time features. The DP can skip attacks or releases, permits overlaps with ordered releases, and retains alternative edges in the output. Crossing interval hypotheses remain in the alternatives. This pass did not test a separate sound-family-conditioned duration prior. Duration and acoustic family cues enter through interval and contextual features.

## Complete intervals

| Configuration | Both edges correct | Complete proposals | Precision | Recall | Open starts | Open releases |
|---|---:|---:|---:|---:|---:|---:|
| E13 greedy | 149 | 323 | 46.1% | 32.5% | 96 | 126 |
| E14 local ranking | 94 | 174 | 54.0% | 20.5% | 245 | 275 |
| E14 ordered global pairing | 93 | 174 | 53.4% | 20.3% | 245 | 275 |
| Global plus novelty releases | 93 | 178 | 52.2% | 20.3% | 241 | 277 |
| Global plus novelty starts and releases | 93 | 179 | 52.0% | 20.3% | 241 | 276 |
| Follow-up with greedy pairing prior | 148 | 324 | 45.7% | 32.2% | 95 | 125 |
| Follow-up plus selective edge recovery | **156** | 363 | 43.0% | **34.0%** | **59** | 140 |

The fixed threshold discarded valid pairs. Dynamic programming could not compensate for low interval scores. E13 matched both endpoints independently for 168 references. The reference-assisted optimiser could recover 163 complete intervals from the fixed pairing pool while respecting endpoint uniqueness. The generous fixed-threshold recovery pool raised the diagnostic ceiling to 216 but the scorer realized only 93. The follow-up's narrower pool allowed 180. These bounds use annotations to choose candidate pairs and are diagnostic.

The follow-up preserves a modest score advantage for existing greedy links. It searches for releases near strong attacks using novelty and local multi-resolution peaks and can offer one onset near an unused release. Selected intervals use 54 new releases and three new starts. Fifteen correct intervals use a new release and one uses a new start. Improvement was uneven across recordings. In study order the complete-match counts changed from 29, 5, 18, 23, 32, 13, 29 to 28, 7, 20, 25, 33, 14, 29.

Using the overlap definitions in the protocol, heuristic merges increased from 52 to 55 and heuristic splits from 15 to 18. Three of 47 overlapping reference pairs were recovered as overlaps, compared with two in E13. The adjacent-boundary audit at a ±3 ms contact band recovered 17 contacts as contacts, compared with 15 in E13. Widening the search around following attacks does not guarantee that the preceding release will land on the correct side. The individual cases and all denominators are available in the JSON.

## Boundary detection

F1 is given as onset / release. It matches one-to-one and sets aside unmatched proposals outside labelled spans. Both interval endpoints and unassigned learned edges are accounted for. The primary mask contains 510 starts and 506 releases.

| Stream | 10 ms | 20 ms | 30 ms | 50 ms | 100 ms | All at 30 ms |
|---|---:|---:|---:|---:|---:|---:|
| E13 learned | 52.9 / 43.6 | 65.7 / 55.3 | 68.3 / 62.0 | 71.4 / 65.3 | 76.6 / 72.1 | 64.8 / 58.3 |
| E14 selective | 53.1 / 44.4 | 66.2 / 55.9 | 68.8 / 62.9 | 71.9 / 66.8 | 76.5 / 72.8 | 65.2 / 59.3 |

At 30 ms, onset precision / recall changed from 76.8% / 61.6% to 76.9% / 62.2%. Release precision / recall changed from 73.0% / 54.0% to 68.8% / 57.9%. Misses changed from 196 to 193 starts and 233 to 213 releases. Absolute matched error median, P90 and P95 on E14 were 5.3, 14.1 and 17.4 ms for starts and 6.3, 21.1 and 25.1 ms for releases. These exclude misses. Charging every unlabelled proposal as an error gives F1 of 68.0 / 58.1 versus 67.6 / 57.2 for E13. Separate files provide all existing detector and tolerance comparisons.

## Acoustic families

| Family | E13 conditional | E14 enhanced only | E14 protected mixture |
|---|---:|---:|---:|
| Vowel-like | 87/89 | 87/89 | 87/89 |
| Frication or noise | 43/49 | 43/49 | 44/49 |
| Inhalation | 10/11 | 10/11 | 10/11 |
| Closure-like | 4/15 | 3/15 | 3/15 |
| Nasal | 1/11 | 0/11 | 0/11 |
| Total | 145/175 | 143/175 | 144/175 |

Pitch-normalised harmonic summaries and neighbouring spectral and voicing features did not improve nasal and closure recognition on these small subsets. The follow-up uses the established family posteriors and preserves the enhanced votes as diagnostics. Joint accuracy rose from 42/131 to 46/131 when taking the highest vote with both edges within tolerance. The operational option abstains below a .53 vote and gets 39/131, with 112 abstentions among all 363 complete proposals. Vote fractions are uncalibrated. The score matrices distinguish missing intervals from abstentions. Literal text remains open beyond the available phonetic cues.

## Repetition, pitch and case examples

The selected follow-up retained 24/32 eligible starts after an identical consecutive label. It recovered 20/31 eligible complete intervals in that subset, up from 19. T01 retained seven distinct starts and five matched spans. T43 retained 13 starts and improved from ten to eleven matched spans. Its added `da` is 327.5–435.0 ms against 329.0–439.8 ms. Both clips have zero words in greedy ASR. Pitch, interruption, continuity and reset cues are separate fields. Missing pitch remains unknown. Duration flags express length and carry no word identity.

T03's `uh` recovered a release at 1415.0 ms against the reference 1417.1 ms. T02's `has` is a different kind of case. The hand-marked interval is 1182.1–1290.7 ms. E13 and the selective follow-up both pair the acoustic interval 1175.0–1292.5 ms. CTC's fused `sentenceas` has an alternative reading `sentence / has`. The character-based cut estimate is 1156.4 ms and the nearby independent 1175.0 ms attack supports an internal split. This supports a candidate, while the identity `has` still depends on the lyric context. The neighbouring `be` demonstrates a failure. E13 ended it at 1382.5 ms against 1383.2 ms in the reference. The follow-up moved the release to 1450.0 ms, losing that match. T24 also lost a previously good `I/ai` interval.

## Lyrics

The comparison uses E13's 24 provisional phrases with 164 ordered words. Extra output can include genuine surrounding words. CTC windows are emission times. This reference does not supply independent exact word timings, so word timing accuracy and whole-song WER are unavailable.

| Branch | Ordered words | Whole phrases | Output outside match | Acoustic links among 309 emitted words |
|---|---:|---:|---:|---:|
| Greedy CTC | 133 | 11 | 46 | — |
| CTC and sheet | 139 | 11 | 40 | — |
| E13 acoustic and contextual | 138 | 11 | 41 | 194 |
| E14 fixed-floor joint | 135 | 11 | 44 | 120 |
| E14 selective recovery | 138 | 11 | 41 | 210 |
| E14 selective fused-token alternative | 140 | 12 | 41 | 210 source-word links |

The two split alternatives are T02 and T34. Score the alternative branch explicitly. Keep the fused recognised token, its possible readings and the display hypothesis. For skipped written words, a candidate interval inside the skipped region remains a clue. There is no confirmed insertion or omission. The E14 lexical improvement over sheet context amounts to one ordered word on this inspected set.

## Reproduction and E15

Run `./run.sh /absolute/path/to/new-private-run` from research/e14. The runner verifies the frozen E13 manifests and uses the existing E13 cache. It fits the fixed-floor and follow-up branches, reuses cached CTC emissions, evaluates the E9 fixtures, and writes the shared acoustic candidate layer and all 63 interval comparisons. The small independent fixture pass computes spectra on the local fixtures. It does not rerun music recognition or full-song extraction. The output stores local and master sample positions, stable occurrence IDs, nullable edges, class probabilities, continuity and motion cues, source track, and word links. The original annotation layer remains the reference.

E15 should test joint release scoring that recovers a matched release without reassigning an already good neighbouring pair, using T02's `be` as a regression case. Evaluate share-of-correct-intervals at a fixed proposal count, and use the reference-assisted ceiling to separate coverage from ranking errors. Evaluate a speaker-level nasal/closure probe with compatible data and separately defined labels. Check articulation and pitch on the same occurrence through changes of voicing. Preserve alternate token splits and validate them by recording before assigning them to display text.

### Fixture results and cost

On the separate E9 controls, 116/147 constructed digital retrigger starts were detected by both greedy and selective pairing. Correct complete digital spans increased from 170 to 185 across the full digital control set, including ordinary cuts. Eight continuous controls produced no interior split. The echo still produced one open attack and no complete split. The cached crossed pitch-and-gap controls show that pitch change and interruption can coexist. This pass did not establish reliable natural-vocal discrimination between pitch-only changes and renewed articulation.

On the research Mac, the primary E14 stage used 26.7 s including training, evaluation and serialization. Held-out clip processing including candidate classification and reference diagnostics used 15.7 s within that total. The follow-up took 18.5 s including its fold fits, scoring and outputs. The independent small-fixture run took 17.3 s. Peak RSS was about 610 MB for the primary process and 625 MB for the follow-up on the initial run. Replay peaked at 658 MB for the follow-up. The comprehensive candidate files occupy 1.95 MB for the primary and 2.87 MB for the follow-up. The selected shared timeline is 0.64 MB. These figures are decimal and exclude the reused E13 observation cache.

The fresh E14 replay reproduced benchmark counts, sample selections, per-clip audits and lexical paths. Parallel tree reductions produce insignificant floating-point variation in scores below 10⁻¹². The verifier allows this tolerance for real-valued fields and compares integer positions, labels and counts exactly. The original E13 artifacts and imported listener references remain the frozen comparison.

Use `python3 verify.py RUN_A RUN_B` to compare stable outputs. The original fixed-floor control artifact is controls.json. The extended control replay, which includes the follow-up variants, is controls-extended.json in the delivered run. A new complete run writes all variants to its controls.json.
