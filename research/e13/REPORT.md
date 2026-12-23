# E13 · Joint articulation and ownership

**Keep the timing and group experiments disabled.** The frozen candidate saved 39 estimated word fixes on each partition, protected releases better than E12 and cleared both workload thresholds. It lost six good evaluation starts against a budget of one. It failed to identify which side owned most individual acoustic events. No production code, project timing, media, model, preset or rendering behaviour changed.

## What improved

All 184 E12 snapshot hashes passed. The native, adaptive and inferred-only comparisons reproduced the prior workload and damage counts from cached evidence. These eight 75-second E3 excerpts are retrospective. Songs 01–05 provided whole-song development folds. The selector and cuts were frozen before 06–08. No independent labels were available. The new annotation exercise is pending.

| Method | Dev fixes | Eval fixes | Dev losses S/E | Eval losses S/E | New >200 ms D/E |
|---|---:|---:|---:|---:|---:|
| Native | 399 | 242 | 0/0 | 0/0 | 0/0 |
| E12 adaptive | 368 | 200 | 1/19 | 3/9 | 0/2 |
| E12 inference only | 312 | 162 | 4/15 | 6/12 | 1/4 |
| Predicted contact | 355 | 181 | 0/26 | 0/11 | 2/1 |
| Full joint, before utility gate | 318 | 158 | 3/21 | 6/14 | 3/1 |
| Full joint, gated | 385 | 224 | 2/3 | 4/3 | 0/0 |
| Without character features, gated | 376 | 210 | 2/2 | 3/1 | 0/0 |
| **Selected spacing and context model** | **360** | **203** | **2/1** | **6/1** | **0/0** |
| Reference-assisted candidate choice | 194 | 89 | 0/0 | 0/0 | 0/0 |

Fixes count words requiring an occurrence or >100 ms timing correction. Losses count previously correct starts/ends at 100 ms against the original identity matches. No new >500 ms errors occurred. The last row uses the answer to select among available times, an unattainable timing bound for those candidates. It leaves spelling and missing words unchanged. The full model before the utility gate retains the identity, duration and high-trust safeguards.

| Selected edge | Moved / total | Better / worse | Unchanged | Rescued / lost at 100 ms | Median / P90 / P95 ms |
|---|---:|---:|---:|---:|---:|
| Dev start | 186 / 980 | 113 / 66 | 794 | 18 / 2 | 36.35 / 91.81 / 112.51 |
| Dev end | 286 / 980 | 198 / 83 | 694 | 34 / 1 | 41.20 / 143.95 / 233.16 |
| Eval start | 154 / 636 | 100 / 52 | 482 | 18 / 6 | 34.20 / 83.86 / 107.03 |
| Eval end | 197 / 636 | 148 / 48 | 439 | 37 / 1 | 43.00 / 144.03 / 215.07 |

Better/worse count strictly changed errors on matched identities only. Unchanged includes protected, unsupported and unresolved edges. The workload fell 9.8% and 16.1% versus native. Evaluation starts within 100 ms rose from 569 to 581 of 662 references, releases from 451 to 487. Original matched coverage stayed 948/1,064 and 622/662. Native evaluation end P95 was 230.55 ms. E12 adaptive reached 206.73 ms and three fewer evaluation fixes, at the cost of more damaged releases. The full joint model reached 163.29 ms with the utility gate removed, but damaged 20 good evaluation edges.

All six lost evaluation starts were already 62–99 ms from the reference. The moves took them to 101–124 ms. The development-selected start cutoff allowed mildly negative predicted utility. Do not repair this in hindsight by changing the cutoff on 06–08. Use the fixed [curves](coverage.png) and the raw counts. Evaluation damage among attempted edits was 3.90% for starts and 0.51% for ends. The stricter adoption budget uses all originally correct edges. Integer sample rounding preserved all selected 100/200/500 ms crossing counts.

## What the model understood

Native gap length predicted continuity on development songs, yet unconditional copying would have spoiled 59 good ends. The selected model predicted close contact on 536/609 evaluation pairs. Of these, 484 were within ±35 ms, out of 514 actual contacts. The full acoustic model improved the contact Brier score from .102 to .089. Better contact prediction did not translate into safer timing.

The four-way relationship vote recovered 509/509 touch-like pairs and 10/44 larger separations, but 0/50 brief gaps and 0/6 overlaps beyond 10 ms. Of 1,009 unique within-pair landmark candidates, 375 were near both labels, 77 near only the release, 101 near only the attack and 456 near neither at 30 ms. The largest posterior category correctly identified 45, 0, 1 and 450 respectively. **Proximity is a weak proxy for physical ownership.** Common timing geometry dominates the vote. The selector makes a statistical timing inference, with no verified phoneme identity.

Of 609 matched evaluation pairs, 575 had lead-only labels at both exact word intervals and 34 had shared or ambiguous lanes. No unambiguous lead-to-backing switches appeared there. Development had seven such cross-lane pairs. Concurrent backing activity occurred around 398 evaluation pairs. Neither source contrast nor aligned labels identify the actual singer or separate leakage from a double. None of the 11 edited evaluation ends flagged for concurrent frication and voicing crossed the 100 ms threshold in either direction. A quiet interval can indicate closure. A descending envelope can indicate decay. Neither establishes the end of direct articulation. Unknown tails stay unset.

## Missing initials

On four additional singers, moving the onset to the second group gave **8/25** correct initial groups with both edges within 30 ms using broad classes, versus 4/25 using exact phone support and 2/25 for E12 trust. Ten broad-class claims included two misses. The second onset remained within 30 ms in 24/25. The hard deletion used by E12 led to 0/25 initial claims versus E12's 16/25. Softened deletion and deletion plus another vocal each yielded zero claims. Earlier singers still had one false claim in each softened deletion condition. A skip only indicates insufficient support.

With the original initial anchor, broad classes recovered 9/25. An 80 ms early anchor yielded 3/25, a weak ramp 3/25, half removal 8/25 and overlapping vocals 1/25. These are controlled interventions on annotated singing, with expected word and pronunciation supplied. The displaced test gives the surviving suffix onset as the prior. Suffix recovery is therefore conditional. Natural group intervals wholly inside the local view yielded 28/43 correct broad-class labels versus 16/43 exact phones, with fewer possible classes. Development contained just six eligible words. These results cannot qualify arbitrary-language highlighting or establish natural omissions.

## Repetition and controls

Refining the existing 25 runs retained 8/16 reference overlaps, 15 off-reference detections and one exact count. Median nearest-fragment error changed from 253.05 to 249.85 ms on 74 reference boundaries. Hits within 20 ms rose from 3 to 14. This remains worse in median than E11's 143 ms with 237 detections. Coverage is sparse. Never convert an attenuated repeat into an asserted echo or a new lyric solely from waveform similarity.

Cached controls show why exposure to these cases matters. Maybe One More had 3/3 unlinked firework events, 21/25 unlinked events in pseudo-Polish and four repeat reports around the rapid retriggers. Single File scat had 14 unlinked events. The Courtesy Forecast chant had 47 events but no reported repeat. Verdict Garbage had 39 attack marks across five events during the sustained passage. Poor Decision's eeps, chops and objections were all unlinked. Birthday interruptions had 40 attack marks. O Come, Save Me had eight lead and nine backing events. Some clip transcripts were deliberately empty. These counts describe the cached evidence, not ground truth. Voice Forge controls, including frication, reduced, Polish, Spanish, invented and scat takes, remain synthetic probes.

**Next study.** Prioritise distinguishing adjacent words with short real gaps from merged or overlapping sounds. Train on independent edge and source labels before attempting another start gate. Retain the null-initial path as an experiment. The 63 listening tasks are a focused error study. They cannot alone establish a rare-regression rate or an end-to-end workload benefit.
