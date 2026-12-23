# E18 · Pronunciation lattice and karaoke timing

The pronunciation lattice improved internal sound-group timing on a small independently labelled singing set. It did not improve estimated karaoke correction workload on the original hand-timed songs. On the evaluation excerpts, raw pronunciation alignment reduced median onset error from 34.7 to 21.6 ms and release error from 55.7 to 40.1 ms, while increasing the number of word fixes from 240 to 280. Both acceptance experiments kept the starting timings.

## Word timing and correction workload

The benchmark uses eight 75-second lead excerpts from the original E3 karaoke project. The references contain 1,701 confirmed lead or both-lane occurrences after excluding uncertain and backing-only marks and folding simultaneous same-word events. The original annotation files are the scoring reference. E18 aligns with the cached native recognised sequence and separate untimed lyric sheets. It does not get the hand-timed word bounds as anchors.

The primary metric estimates the number of word corrections, not editing time. Each missing, displaced, wrong, duplicate or extra occurrence contributes one fix. A matched occurrence contributes one more if either boundary is outside tolerance. For timing comparisons, correspondence is fixed using the native prior so shifts cannot claim a different nearby reference. The rematched E5 score is reported separately. An edit within tolerance benefits the timing error distribution and does not change the correction count.

| Method | Dev fixes at 100 ms | Eval fixes at 100 ms | Eval newly wrong words | Eval words fixed | Eval onset / release median |
|---|---:|---:|---:|---:|---:|
| Native timing | 382 | 240 | 0 | 0 | 34.7 / 55.7 ms |
| Frozen E13 timing | 343 | 201 | 6 | 45 | 34.2 / 43.0 ms |
| Acoustic-only E18 | 495 | 289 | 103 | 54 | 24.1 / 42.5 ms |
| Pronunciation-aware E18 | 481 | 280 | 102 | 62 | 21.6 / 40.1 ms |
| E18 with calibrated acceptance | 382 | 240 | 0 | 0 | 34.7 / 55.7 ms |

The held-out partition is 06–08, with 622 fixed matches among 660 reference occurrences. Under E5's rematching, pronunciation-aware workload was 279 rather than 280. At 200 ms, native required 88 word fixes and pronunciation-aware required 96. Onset P95 worsened from 115.8 to 161.0 ms and release P95 from 230.6 to 234.8 ms. Median improvements cannot compensate for these failures. Single File accounted for 34 of the 40 net added fixes. Not Later Now improved from 67 to 65, and The Courtesy Forecast worsened from 76 to 84.

The pronunciation term recovered eight more words within 100 ms compared with timing-only E18 on the evaluation partition. The two versions use identical acoustic evidence, candidate boundaries and anchor criteria. The initial margin calibration on 01–05 selected full abstention. The secondary endpoint classifier was cross-fitted on those five songs, then evaluated on 06–08. It also chose full abstention, starting from either native or E13. It reproduced 201 evaluation fixes starting from E13. The existing E13 comparison has its own known onset regressions and retains its prior research status. No proposal quota determined generation, selection or evaluation.

| Original excerpt | Native fixes | E13 fixes | Pronunciation-aware fixes |
|---|---:|---:|---:|
| Maybe One More | 115 | 111 | 116 |
| O Come, Save Me | 64 | 59 | 92 |
| Now or Later | 73 | 64 | 83 |
| Unlucky | 68 | 56 | 89 |
| Verdict Garbage | 62 | 53 | 101 |
| Not Later Now | 67 | 57 | 65 |
| Single File | 97 | 82 | 131 |
| The Courtesy Forecast | 76 | 62 | 84 |

## Internal groups and unrecognised sounds

The original E3 songs give manual word boundaries and a small set of marked fragments, repetitions and vocalisations. They lack a systematic independent phone reference inside ordinary words. A direct claim about complete internal highlighting on those songs would be unsupported. Two supplementary comparisons measure what the current evidence supports.

1. **Independently phone-labelled singing.** Use four previously designated NUS held singers and the existing E10 word lookup. Among 25 eligible lookup hits, 24 had an exact match between broad eSpeak and reference family sequences. One incompatible inventory mapping was excluded. Restrict scoring to the two sides of each interior group junction. With reference word bounds, the lattice recovered **26/48** edges at 30 ms, with 31 predictions and 17 abstentions. Uniform subdivision recovered **12/48**. On the 31 jointly evaluated edges the comparison is **26 versus 9**. With both word bounds shifted later by 60 ms, the results were 17/48 versus 2/48. With both shifted earlier, they were 8/48 versus 16/48, and the lattice abstained on 29 edges. This is a small known-word transfer diagnostic. The direction of anchor error matters. The result does not yet establish end-to-end internal timing in karaoke.
2. **Hand-timed fragments in the original songs.** On 46 confirmed lead/both repetitions, partials and vocalisation spans, the protected spelling-independent stream recovered **17** complete intervals at 30 ms, and the full alternative pool contained **23** matches. The continuous state path recovered 14. The pronunciation path linked two and uniform within-word subdivision found four. These are one-to-one coverage counts against a sparse reference, with competing and unlabelled proposals elsewhere. They are evidence that word-constrained search leaves useful sounds unexplained.

The T02 clip retains the raw “sentenceas” CTC emission and the contextual “sentence / has” route. The split's second word has independent candidate intervals such as 1172.5–1295 ms with unknown acoustic identity. The first word has no single supported span in the compact local lookup. There is no lexical timing claim for that segment. E17's original observations, including the protected “be”, remain addressable in the independent layer. The split depends on both text and acoustic evidence.

## How alignment works

- Freeze the acoustic layer first. Reuse E13 onset/release detection and weak-release repairs, E16 multiscale coherence and attributes, and E17 boundary preferences, restarts and protected selection. Run against cached native-rate lead evidence. The 11,420 complete acoustic hypotheses over the eight excerpts include disagreements and unused regions. A fixed proposal budget would hide those differences. Acoustic models are trained on the disjoint seven E13 sound recordings. E17's fitted ownership and interval weights are used as an ensemble.
- The pronunciation lattice contains recognised and sheet alternatives, weak English reductions, final consonant reductions, a fragment path, renewed prefixes, full repetitions and an omission option. The optional reading path proposed 38 omissions. That path is retained for review. The strict pronunciation timing path chose 76 fragment routes and eight reduced forms, with no recognised word deletions committed to the timing output. Neither the reduced forms nor the fragments have independently verified lexical identity. Supplied-word insertion alternatives require two reliable acoustic/text anchors and a physically supported gap.
- Link groups monotonically to independently proposed acoustic regions. Each group can remain unresolved with null start and end. A phonetic spelling provides weak family preferences. It does not create missing times. A word can span several regions, and the acoustic layer retains overlaps, open endpoints and modulations. Within the selected research output, unassigned acoustic IDs are computed from the actual links and stay available.
- Run a forward pass and backward max-marginal pass over the word timing alternatives. Exact sheet/native text agreement plus nearby independent acoustic support can fix both endpoints, as can a manual lock. Sixty-five slots were fixed, including acoustic anchors and any clip-edge restrictions. Optional omission states retain the prior window only for neighbouring geometry. The primary timing comparison holds word identity fixed. The native sound-group proposals are exported as hypotheses after the word correction gate abstains.

The corpus is retrospective. The E3 listener edited and confirmed word occurrences, and those same eight excerpts informed earlier versions. Acoustic cohort separation prevents direct training on their annotations, but prior engineering has seen these songs. No additional annotator or listening pass was required. The workload numbers are the correction-count proxy on these excerpts. Use the independent occurrence stream and retain the current word times when inspecting the new group hypotheses.

Reproduction, measurements and output contract (not published)
