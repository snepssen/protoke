# E19 · Acoustic ownership and hierarchical lyric timing

**Inspecting beyond a word's published bounds improved internal timing in the singing benchmark. The word timings stayed fixed.** On cached predicted word bounds, flexible inspection recovered 18 of 44 internal edges within 30 ms, up from nine with strict inspection. It issued 24 predictions, with 18 correct and 20 abstentions. The joint correction experiment still increased estimated fixes, so the calibrated C policy kept the original word times.

[Full benchmark tables](RESULTS.md) · [Timing schema](SCHEMA.md) · Reproduction and handover (not published)

## Why E18 broke good words

E18's four evaluation counts reproduced at 240 native, 201 E13, 289 acoustic-only and 280 pronunciation-aware fixes at 100 ms. Its pronunciation route fixed 62 words and lost 102. Onset and release medians were 21.6 and 40.1 ms. Onset P95 was 161.0 ms.

The audit classified the 120 newly bad endpoints from those 102 previously correct words by geometry. It found 41 within 30 ms of a neighbouring reference edge, 34 in a neighbouring word, 34 inside their own word and 11 outside those regions. Forty-six of 64 bad onsets moved too early relative to the reference. Thirty-six of 56 bad releases were too early. These patterns support treating the two word sides as a shared local problem. A nearby timestamp does not identify which articulation or lane produced the spectral change.

Single File lost 62 previously good words and gained 28, increasing the workload by 34 fixes. Thirty-four of its bad onsets and 16 of its bad releases were at or inside a neighbouring word. The plotted example “Clocked” pulls its release into the word while the nearby independent event geometry still supports a vowel. That vowel link is retained as a hypothesis inside the fixed word. The other evaluation clips lost 16 and 24 words respectively. Every loss and its original and proposed samples is in the private audit.

## Word junctions and correction safety

Mode A takes the original outer bounds and strict E18 internal search. Mode B inspects up to 100 ms on either side while keeping those same published bounds. Its observations can cross a word's exterior. Mode C scores possible previous releases and following attacks jointly, with independent clocks, movement costs, acoustic class evidence, and a penalty for changing the prior relation without support. It permits gaps and overlaps. It does not force both edges onto the same cut.

| Evaluation path | Fixes at 50 ms | 100 ms | 200 ms | Newly wrong at 100 ms | Fixed at 100 ms |
|---|---:|---:|---:|---:|---:|
| Native, A and B | 474 | 240 | 88 | 0 | 0 |
| Frozen E13 | 417 | 201 | 85 | 6 | 45 |
| E18 pronunciation-aware | 441 | 280 | 96 | 102 | 62 |
| E19 C raw candidates | 440 | 278 | 92 | 55 | 17 |
| E19 C accepted | 474 | 240 | 88 | 0 | 0 |

Mode C's raw onset median/P90/P95 were approximately 20.0/118.4/155.8 ms, and release errors 49.5/172.9/234.0 ms. Native was 34.7/93.0/115.8 and 55.7/166.8/230.6 ms. Raw C broke fewer correct words than E18 and repaired fewer. Its evaluation workload fell by two fixes compared with E18 and rose by 38 against native. The development sweep failed the stated repair and risk criteria at every finite threshold. C accepted no timing corrections. The primary exports keep each native word's original master samples. No manual flags were present in this ASR baseline. A locked-overlap fixture verifies that manually protected endpoints cannot be proposed at different coordinates.

In the 598 scorable evaluation junctions with adjacent matched words, C raw reproduced 192 relations versus 148 for native, 202 for E13 and 266 for E18. C raw recovered one of six reference overlaps, up from zero for native and E18. It recovered 125/351 contacts, 21/168 short gaps and 45/73 separations. Contact bias and poor short-gap recall persist. A true shared or overlapping relationship is especially underrepresented in this cohort. Simultaneous evidence for two words is kept as a hypothesis rather than required timing equality.

## Internal timing and imperfect anchors

Twenty-four words from four independently phone-labelled NUS singing takes matched the same broad family sequences. One inventory mismatch was excluded. Two of the compatible words had no cached native prediction. For the predicted-anchor analysis, the denominator is 44 edges among 22 words. Counting the two absent words gives 18/48 across all compatible words. These are known-word transfer results, including the reference-bound condition, and do not establish end-to-end karaoke accuracy.

| Outer bounds | E18 A hits / predictions at 30 ms | E19 B joint | E19 agreement only | Reference edges |
|---|---:|---:|---:|---:|
| Reference | 26/31 | 31/36 | 27/31 | 48 |
| Cached predicted | 9/10 | 18/24 | 15/19 | 44 |
| 20 ms early | 16/25 | 31/36 | 27/31 | 48 |
| 20 ms late | 21/22 | 31/35 | 27/30 | 48 |
| 60 ms early | 8/19 | 29/35 | 27/33 | 48 |
| 60 ms late | 17/19 | 28/34 | 23/27 | 48 |
| 100 ms early | 8/20 | 17/27 | 9/16 | 48 |
| 100 ms late | 8/12 | 20/27 | 19/22 | 48 |

At cached predicted bounds, B joint edge precision/recall at 20, 30 and 50 ms was 62.5/34.1%, 75.0/40.9% and 75.0/40.9%. Strict A had 90.0% precision at 30 ms with 20.5% recall. Both group edges met 30 ms in 12 of 44 groups for B joint, five for A and four for uniform subdivision. B attempted 24 groups. On reference bounds B's both-edge count was 26/48 against 24/48 for A and 12/48 for uniform. In the predicted condition the 18 successful B edges comprised four nasal, 11 vowel, two noise and one closure. Samples of the less frequent families remain too small for general closure or nasal accuracy claims.

The independent forward and backward paths hit 17 and 16 edges at predicted bounds. The joint path hit 18. Agreement was 15/19 precise (78.9%) against 18/24 (75.0%) for the joint path. At a 100 ms early shift its precision was 9/16 against 17/27 for the joint path, so agreement alone is an unreliable confidence gate. In a separate oracle-family phrase probe, seven strong internal landmarks were eligible across 27 phrase/shift cases, and all seven met the 30 ms threshold on both edges. Fixing those landmarks left neighbouring group recovery at 9/14, unchanged from free decoding. Reliable anchors were found on this small probe, but their downstream benefit remains unproven.

The boundary model combines short-window flux, broadband/frication, level dips, voicing, relative mel envelope change, five-scale coherence and E17 renewal. The diagnostics retain pitch-relative harmonic-envelope motion, spectral shape and raw pitch. The broad bands are resonance proxies. They do not measure independently resolved formants. Pitch motion gives no direct reward for a new attack. Competing groups can point to the same evidence without creating separate fabricated times. The independent stream stays available if the pronunciation route skips an expected consonant, reduces a function word or leaves a region unidentified.

## Hierarchical coverage and independent events

The eight karaoke excerpts had 1,616 native words. B linked 1,978 group hypotheses compared with 1,276 under strict association. Of the B links, 1,044 extended outside the published word. Those are inspection evidence about clipping and coarticulation, not timings eligible for highlighting. A stricter local display check required direction agreement, endpoint support, containment, time order and no contested acoustic ownership across words. Only **3/1,616 words (0.19%)** passed as complete sound-group paths. **Zero** had a complete supported multi-syllable path. The other **1,613 words (99.81%)** used whole-word fallback. Occasional partial syllable hypotheses remain visible for review. These are conservative eligibility counts, not independently verified highlighting accuracy or an estimate for a whole song.

All 11,420 independent candidates retained their original coordinates. Of those, 9,515 had no E19 word hypothesis, including 1,657 acoustically protected candidates. “Unassigned” includes duplicate alternatives, uncertain vocal candidates and possible leakage. It is not a count of performed sounds. All 17 protected matches among the 46 hand-timed non-lexical/repeat/fragment spans remained exactly preserved and unassigned. The full pool still contained 23 matches. E18's pronunciation path contained two. The original annotations come from a single listener familiar with the songs, aided by slow playback and spectral inspection. The labels are medium-to-high-confidence references with possible spectral anchoring.

| Case | What the existing evidence supports |
|---|---|
| Poor Decision eeps and rhythmic chops | Independent activity and restarts survive without words. The cached eeps passage had 31 state-change candidates and seven additional restart hypotheses. The fresh registered chop-lane run is separate. |
| Single File yodelling and dense words | The yodel passage retained 40 state changes, 21 pitch observations and no added restart in the cached adaptive comparison. Its dense words account for the largest timing regression. |
| Now or Later repeated “No” | Two of three annotated starts matched in the protected stream at 30 ms. Neither protected nor full pool matched a complete word span, showing why a restart cue cannot supply an exact release. |
| Digital stutters | E17 adaptive recovered 129/147 repeat starts against 80/147 state-only and 116/147 E13. It had 212 unmatched attacks against 124 state-only and 139 E13 on pre-effect digital truth. E19 preserves those inputs. |
| Maybe One More firework and pseudo-Polish | The firework has a separate pitch and noise trajectory from the word timeline. E13's pseudo-Polish audit had 21 unlinked events out of 25 over the supplied case window. Those counts do not verify linguistic tokens. |
| The Courtesy Forecast invented-language repeat | The lyric author confirmed another line. The cached 305.35–308.35 s similarity window is a hypothesis. The repeat remains without certified words or exact time. |
| Verdict Garbage extended vowel | During 209–215 s the state trace had one cut, the adaptive detector added three and the pitch trace had six changes. All nine synthetic sustains had zero E17 adaptive cuts. The real sustain remains a false-split risk. |
| O Come, Save Me backing counter-lines | The registered lead and backing share master time. The 8-second lane runs produced 52 and 37 complete acoustic candidates respectively, with 11 and one protected. This is diagnostic evidence, with unresolved backing timing and no word attribution to the backing candidates. |

## Answers and next direction

1. **Can ownership-aware inspection help while protecting words?** Yes for measured internal timing on the small NUS transfer test. B expands evidence inspection and leaves every published word coordinate intact. C does not justify automatic word correction.
2. **How sensitive is it to word timing?** With ±60 ms shifts, B retained 28–29 of 48 edges versus A's 8–17. At ±100 ms it fell to 17–20 of 48. A wrong neighbouring articulation can still win.
3. **How much fine highlighting is supported?** In these excerpts three words meet the complete sound-group contract and none meet the complete syllable contract. Conditional pronunciation timing on known words is much stronger than complete rendering eligibility on the original songs.
4. **What can drive expression independently?** Tracked voicing and F0, activity/energy, sustained coherence, frication and corroborated restart cues. They can support continuous motion on vowels, yodel contours and discrete bursts without recognised words. Quiet whistling, laughter identity and stem or delay attribution remain uncertain. The output supplies evidence, with no change to rendering or presets.
5. **What is the next bottleneck?** Temporal ownership and confidence calibration. Wider windows improve recall but often expose conflicting nearby evidence. Focus next on recognising when a group is localisable within the correct word and whether its two boundaries are good enough to publish. Use the fixed words, scored NUS anchor shifts, real sustained vowel and dense Single File failures as regressions. Revisit automatic word correction only when development and held-out workload improve with controlled losses.

The evaluation partition was explored in earlier research. Results are retrospective, with no new human labels or full-song accuracy claim.
