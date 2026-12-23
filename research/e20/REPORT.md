# E20 · Competitive ownership and partial pronunciation

The partial timing contract retained at least one internal landmark in **799 of 1,616 words**, including **796** that still lacked a complete sound-group path. All published word samples and all **11,420** independent acoustic observations were preserved. These are rendering eligibility counts. The ordinary karaoke excerpts lack dense independently verified phone timing.

On phone-labelled singing with cached predicted word bounds, the partial rule accepted **13 of 44** internal edges and all 13 were within 30 ms. E19's joint path recovered **18 of 44** with 24 predictions. E20 provides a more selective point on the same acoustic evidence. It does not improve the underlying detector's recall.

[Full benchmark tables](RESULTS.md) · [Partial timing schema](SCHEMA.md) · Reproduction and handover (not published)

## 1. Why nearly all E19 words failed

The replay matched E19's three complete sound-group paths and zero complete multi-syllable paths. Of the 1,613 words that failed, **464 failed exactly one rule** and **1,149 failed several**. Missing groups dominated. Containment mattered much more in combination than in isolation.

| E19 criterion | Words affected | Sole blocker |
|---|---:|---:|
| Missing expected group | 1,418 | 403 |
| Observed support outside the published word | 928 | 20 |
| Release confidence below the rule | 350 | 1 |
| Onset confidence below the rule | 297 | 0 |
| Directional disagreement | 235 | 1 |
| Contested occurrence | 140 | 0 |
| Invalid observed order | 57 | 0 |
| Fewer than two candidate groups | 154 | 39 |

The most common two-rule combination was missing group plus containment, affecting 354 words. Separate diagnostics identified 490 words with unresolved expected family, 219 with incomplete syllable associations, 67 that chose a pronunciation alternative, 33 with a stronger competing family score, 52 with decay-tail cues and 26 with possible stem leakage. These do not independently establish a mismatch, a delayed copy or a voice identity. Sustained continuity appeared in 744 words. That is context for fragmentation checks, with no dense truth for false splits. The longstanding sustained-vowel control remains a more direct check.

The containment audit located all **1,044** outside-word group observations. For 1,014 a reviewed word was available. Of those, 650 were geometrically compatible with the reviewed word despite crossing the ASR bounds, and 118 compatible with an adjacent reviewed interval. Some may satisfy both tests. Across all observations, 636 overlapped an adjacent ASR prior, 446 had sustained continuity, 120 used a contested candidate, seven were long relative to the word, 45 had restart evidence, 32 had decay-tail cues and 19 possible leakage. Forty-one had none of the descriptive flags. These are overlapping categories. Word references cannot verify which phone occurred in that support, whether both articulations were present, or whether the measured tail belongs to the source voice.

Taken together, the audit supports recovering useful pieces while leaving the unresolved sequence intact. A permissive containment threshold alone would leave almost every complete-path failure in place.

## 2. What competitive ownership improved

E20 retains the 100 ms E19 inspection radius. A small beam scores existing pronunciation paths and variants that can drop one observation or pick another. It compares adjoining words within a bounded history. Small distinct overlaps are admissible, and a separately represented shared-coarticulation hypothesis is allowed when a mixed-family observation straddles the junction. The decoder leaves instrumental activity, tails, unrelated stems and unclear timing as alternative explanations. It penalises competing claims rather than deleting the underlying occurrence.

| Word neighbourhood | Competing claims | Distinct overlap hypotheses | Observed groups | Words with accepted internal edges |
|---|---:|---:|---:|---:|
| One word | 116 | 51 | 1,990 | 763 |
| Three words | 0 | 41 | 1,879 | 799 |
| Five words | 0 | 41 | 1,879 | 799 |

The three-word result was the prespecified presentation path. In Single File it changed 21 associations, removing 19 and adding two. It resolved all 18 counted conflicting pairs in that excerpt. The word-geometry check found 159 claims closer to a neighbouring reviewed word in the one-word path and 106 in the three-word path. Claims compatible with the intended reviewed word also fell, from 1,601 to 1,565. This is a conservative redistribution and abstention result. The ordinary song references cannot establish which competing claim was phonetically correct. The 41 admissible overlaps remain hypotheses. The unit test separately verifies that an eligible mixed-family shared observation can survive.

The controlled adjacent-cluster test using natural phone groups had zero conflicts and unchanged recovery of 11/35 complete groups. In the same-family stress test, 36 phone-labelled groups were given artificially confusable early priors. Competition reduced wrong-neighbour captures from **18 to two** and predictions from **36 to 20**, with **10 correctly timed groups in both paths**. No previously correct group was lost or newly recovered. Two conflicting pairs remained. This demonstrates that abstention can suppress wrong captures under pressure. It does not establish improved natural-word source attribution or additional acoustic hits.

## 3. Partial timing without fabricated cuts

The E20 gate requires the E19 endpoint support floor, direction agreement within 10 ms, a compatible family, and an uncontested observed point inside the unchanged word. It can accept an onset or a release independently. If neither adjoining sound has a supported edge, the renderer keeps a combined unresolved region. Any display progress between observed cuts is optional interpolation and does not enter the benchmark.

| Outer word bounds | E18 correct / predicted | E19 joint correct / predicted | E20 partial correct / predicted | Eligible edges |
|---|---:|---:|---:|---:|
| Reference | 26/31 | 31/36 | 25/25 | 48 |
| Cached predicted | 9/10 | 18/24 | 13/13 | 44 |
| 20 ms early | 16/25 | 31/36 | 25/25 | 48 |
| 20 ms late | 21/22 | 31/35 | 24/24 | 48 |
| 60 ms early | 8/19 | 29/35 | 23/27 | 48 |
| 60 ms late | 17/19 | 28/34 | 13/14 | 48 |
| 100 ms early | 8/20 | 17/27 | 9/13 | 48 |
| 100 ms late | 8/12 | 20/27 | 6/8 | 48 |

On predicted bounds, the partial path's observed precision was 100% in 13 decisions and recall was 29.5%. Counting both absent native words makes recall 13/48. The benchmark has only 24 inventory-compatible words across four NUS takes. The precise subset is small and degrades with severe anchor shifts. The E19 joint path remains better for broad recall. Complete intervals at 30 ms remain 12/44 for the E19 joint path. The E20 presentation gate only scores interior edges. It reports no new both-edge interval hits in this two-group word set. All tolerances, conditional coverage, family breakdowns, onset/release errors and per-take results are in the appendix and machine tables.

Independent forward, backward and joint comparisons reproduced. Removing the single internal-anchor constraint left the NUS known-word counts unchanged. Those words have two groups, so this is not a strong test of a third internal landmark. The separate E19 multi-group probe already found 7/7 credible anchor timings with no gain in neighbours. E20's competition experiment reinforces that choosing which object owns a landmark matters more than simply anchoring a timestamp. Agreement is used for conservative publication. Its degradation under a large early shift shows that it cannot certify accuracy.

On the karaoke excerpts, the policy accepted 1,359 individual edge hypotheses, yielding **1,152 distinct presentation cuts**. There were **796 partial sound-group words**, **78 partial syllable hypotheses**, **three complete sound-group words**, **zero complete multi-syllable paths**, and **817 whole-word fallbacks**. The partial syllable count overlaps the partial group count and indicates a locally supported side with nucleus evidence. The score is a targeted inspection cue. It does not certify the full syllable or supply a letter mapping.

## 4. Sound-family limits

The probes kept the 175 conservative, single-listener reference spans and left each recording out in turn. The existing E16 multiclass result remains 144/175. The new comparison offers the classifier a known pair of candidate families, so it is easier than open family identification.

- **Nasal versus vowel.** E16 recovered zero of 11 nasals and all 89 vowels in the two-family choice. Short and long spectral shape recovered 7/11 nasals at 41% precision and 79/89 vowels. The trajectory and pitch-relative envelope variant recovered 5/11 nasals at 50% precision and 84/89 vowels. Its total tied the 89/100 baseline. The additional nasal calls are useful alternatives, with significant false-positive risk.
- **Closure versus frication/noise.** E16 scored 51/64 overall with 3/15 closures. The trajectory variant recovered 6/15 closures but scored 48/64 overall. Its closure precision was 46%. The simpler shape probe recovered seven closures and scored 45/64 overall. No model replacement is justified by these trades.

These probes use relative harmonic envelopes, multiscale spectral context and temporal spectral motion. They do not measure resolved formants. Separating closure from release/frication and nasal from vowel continuation remains harder than establishing that some acoustic change took place.

## 5. Independent discovery and preview

The 17 protected matches among the 46 hand-timed fragments, repeats and non-lexical events all remain present and unassigned to a word. The full alternative pool still contains 23 matches. There are **9,541 unassigned candidate intervals**, of which 1,665 were protected independently. These counts include alternatives, duplicates, possible leakage and unresolved activity. They are not verified performance events.

The original digital control retains 129/147 repeat starts under the adaptive detector and 212 unmatched attacks on its pre-effect truth. Nine synthetic sustained controls still had zero adaptive cuts. The real Verdict Garbage vowel has one state-cut candidate, three extra restarts and six pitch movements in 209–215 s. The repeated “No” still has two protected attacks and zero complete matches. Poor Decision's eeps and chops, Single File yodelling, the firework vocalisations, the pseudo-Polish and invented-language repeat, Unlucky, and the O Come, Save Me backing lane remain in the microscope or case inventory. The two reanalysed birthday excerpts produced 126 and 146 independent candidates, with 10 and 16 protected. They have no new verified vocal-event labels. E20 does not improve detection on these frozen controls.

The local preview runs whole-word, complete-group and partial adaptive highlighting on one registered audio clock across five excerpts. It includes a real dense-word failure, overlapping candidate assignments, a repetition and an extended vowel. It uses neutral family labels with unresolved blocks. Orthographic and glyph mappings remain optional and empty. Playback, seeking and optional display progress were exercised in Chrome. The acoustic output also exposes voicing, pitch, coherence, activity, frication and restart cues for a future visor consumer. Those cues can inform expressive approximations of humming, whistling, yodelling, laughter, stutter and sustain. They do not classify those activities by name.

## 6. Next bottleneck

The next experiment should test **confidence calibration and targeted sound-family discrimination** on the observed candidate edges. The partial contract is already useful for exposing boundaries without manufacturing equal spacing. The controlled ownership gain came from suppressing wrong assignments, and the class probes still traded rare-family recall for errors on nearby families. On the natural songs, incomplete pronunciation evidence remains much more common than a render-rule-only failure. Keep the 100 ms window and frozen word clock, and improve the reliability of the few decisions that would change what is highlighted. Source separation can be explored on a targeted case with actual lane evidence. Native rendering integration should follow broader verified coverage.

All comparisons are retrospective. The user's single-listener sound references are medium-to-high confidence and were informed by familiar lyrics, slowed listening and spectral inspection. No new annotation or production change was needed.
