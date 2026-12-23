# E13 • Sound recognition on performed lyrics

**Decision.** Keep the spelling-independent detector as a research candidate. Use its onset proposals, retain multiple possible releases and let words refer to several sound occurrences. The detector finds fewer edges than spectral novelty but is more precise. The best immediate research target is recovery of weak and missing endpoints, especially releases. Training a free-form word classifier on these labels alone has poor coverage. No changes to production recognition, media or timing.

## Reference and scope

The lyric author marked 563 intervals across 63 clips (151.2 s, seven recordings). They knew the intended pronunciations, listened at 0.25× and 0.5× among other speeds and inspected the waterfall. Use these as **medium-to-high-confidence human acoustic references**. Three explicit uncertainty flags remain, two draft selections duplicate saved events, and T63's review confirmation is digest-bound. The 130.19 s union of marked intervals leaves 21.01 s unlabelled. Unmarked material stays unknown. The reference includes overlapping voices, repeated sounds, syllables, whole words, partial words and breaths. It is not a standard phonetic inventory.

There is one annotator. Familiarity with the lyrics may influence perception, and visible spectral changes may attract boundaries. Timing agreement with a spectral detector can therefore overstate agreement with hearing alone. Playback rate and cursor precision do not calibrate reaction time. No additional human pass is required. The comparisons are retrospective. Seven recordings share production characteristics and give limited evidence about transfer.

We used the listener's chosen track (62 lead, T51 backing). Track choice is supplied, voice ownership is not evaluated. E9 novelty and direct CNN, E10 continuity and E11 adaptive proposals ran at original clip rates, without lyrics. E12 and earlier E13 correction models require word priors and have no unconstrained edge stream. New models trained on six complete recordings and predicted the remaining nine clips, repeated seven times. Neither frame nor interval training sees that fold's labels. Prior E9/E10 weights stay fixed. All decisions about secondary diagnostics came after seeing the primary results and are explicitly exploratory.

## 1. Boundary detection

F1 percentages for **start / end** use separate one-to-one assignments at each tolerance. The main mask uses 510 starts and 506 ends, excluding the three unsure spans and endpoints within 25 ms of a cut. The final column includes every endpoint, 563 of each. We match before excluding unmatched proposals outside labelled spans. Thus precision measures agreement where reference coverage is known.

| Detector | 10 ms | 30 ms primary | 50 ms | 100 ms | All at 30 ms |
|---|---:|---:|---:|---:|---:|
| E9 spectral novelty | 45.8 / 40.1 | 63.8 / 57.6 | 66.4 / 62.2 | 71.1 / 66.9 | 61.4 / 54.9 |
| E9 direct | 33.2 / 30.5 | 52.8 / 51.3 | 58.6 / 57.8 | 65.7 / 66.9 | 50.6 / 48.8 |
| E10 continuity | 30.1 / 28.8 | 46.8 / 45.4 | 51.1 / 50.9 | 56.5 / 58.9 | 43.8 / 42.4 |
| E11 adaptive | 33.6 / 31.2 | 53.2 / 51.2 | 58.3 / 57.4 | 65.4 / 66.3 | 50.9 / 48.5 |
| New level-only control | 44.7 / 31.2 | 55.2 / 45.5 | 59.3 / 49.1 | 62.7 / 53.3 | 51.8 / 42.0 |
| New acoustic model | 52.9 / 43.6 | **68.3 / 62.0** | 71.4 / 65.3 | 76.6 / 72.1 | 64.8 / 58.3 |

At 30 ms the new model matched 314 starts and 273 ends. Precision was 76.8% / 73.0%, recall 61.6% / 54.0%. Spectral novelty matched 367 / 340, with precision 57.3% / 50.4% and recall 72.0% / 67.2%. Matched median absolute errors for the new model were 5.3 / 6.8 ms. These medians exclude misses. Of 419 / 449 proposals, 10 / 75 were unmatched outside the scoring mask compared with 13 / 19 for novelty. Charging all these unknowns as errors in a pessimistic sensitivity check gives 67.6 / 57.2 versus 63.1 / 56.7 F1. The release advantage is fragile.

| Recording in alphabetical study order | Novelty F1 | Learned F1 | Spectral class hits on supplied spans |
|---|---:|---:|---:|
| 1 | 65.0 / 61.9 | 76.7 / 71.2 | 21/22 |
| 2 | 66.7 / 54.1 | 62.8 / 48.1 | 16/23 |
| 3 | 58.1 / 56.5 | 65.0 / 58.5 | 23/27 |
| 4 | 73.8 / 63.8 | 68.8 / 61.8 | 16/19 |
| 5 | 63.2 / 57.3 | 70.0 / 67.8 | 22/27 |
| 6 | 51.5 / 48.9 | 59.4 / 50.5 | 14/19 |
| 7 | 68.9 / 59.4 | 72.0 / 66.7 | 33/38 |

**Complete intervals.** Among 459 eligible spans, 168 had both endpoints independently matched by the learned stream. Pairing the earliest unused release after each attack, allowing 20 ms of overlap with the next attack, yielded 323 complete candidates, 96 open starts and 149 correct pairs (32.5% recall). Independent matches and complete pairs use different assignments. In the secondary comparison novelty had 240 independent double hits but yielded only 138 correct pairs from 546 proposals. Adding novelty peaks farther than 30 ms from learned peaks gave 152 from 556. Three extra correct pairs cost 233 extra proposals. Keep alternate edges for future joint scoring rather than exposing the union as final segmentation.

## 2. Sound recognition

The raw string is authoritative. A conservative, case-insensitive spelling heuristic identifies 175 non-flagged cues. The remaining 385 non-flagged intervals remain open for this test. These are exploratory families based on the listener's shorthand. They are not verified phonemes. The acoustic classifier uses multi-window spectral shape, spectral change, voicing, pitch and existing detector scores. Duration alone is the control.

| Cue | Duration hits | Acoustic hits | Both edges and class within 30 ms |
|---|---:|---:|---:|
| Vowel-like | 35/89 | 87/89 | 13/55 |
| Frication or noise | 17/49 | 43/49 | 24/46 |
| Inhalation | 0/11 | 10/11 | 5/8 |
| Closure-like | 9/15 | 4/15 | 0/15 |
| Nasal | 2/11 | 1/11 | 0/7 |
| Total | 63/175 | **145/175** | **42/131** |

This is 82.9% versus 36.0% with supplied spans, but only 32.1% jointly recovered after segmentation. Of 131 fully eligible cues, 47 were paired correctly and 42 of those were classified correctly. Ten of eleven nasal cues became vowel-like. Guessing the most common family would score 89/175. Mean per-class recall is 62.4% for acoustics. Exact free-form text matched only 40/560. Just 214/560 labels occurred verbatim in that fold's training recordings. Retain distributions and alternatives, with an explicit unassigned state. A closed-class vote is not a transcription.

## 3. Pitch movement, repetitions and duration

The new detector recovered 24/32 eligible starts after an identical consecutive label, equal to E9 direct and above novelty's 21/32. Both neighbouring starts were independently recovered for 18 pairs. Repetition is never eliminated by text equality. T01 and T43 had no greedy ASR words, yet produced 7 and 13 distinct onset candidates. Long candidates (at least 350 ms) receive a duration flag, not an automatic vowel identity. Unknown ends remain null.

The first attack heuristic fired at all seven detected pitch-change proxy joins as well as all 17 detected renewed-syllable proxy joins. It failed to distinguish the two. A secondary diagnostic keeps pitch change and interruption independent. Among nine pitch proxy joins in T01/T08, seven were detected and six showed a shift above one semitone. Among 22 renewal proxy joins in T05/T25/T43, 17 were detected, 12 had stable measured pitch and five had unknown pitch. T05 and T01 share a recording. The proxy grouping is interpretive, and this result is not an independent classifier score. T59's possible echo remains separate.

The learned model fitted to all seven recordings detected 116/147 digital repeat attacks on the separate E9 fixtures. No attacks fired on the steady, glide, vibrato, warble, tremolo, balance, reverb or backing sustain controls. One fired on the echo. In 36 additional phase-continuous tone controls at known centres, shifts over one semitone detected 24/24 programmed moves with zero of 12 fixed tones flagged. A 16 dB dip detected 18/18 interruptions with zero of 18 continuous controls flagged. The broader attack cue also fired on four uninterrupted cases. These controls demonstrate independent measurements, not reliable vocal rearticulation recognition.

## 4. Words and lyric passages

All 63 clips have output records. Local music CTC uses two seconds of context on each side. A local sequence alignment permits substitutions, skips and extra performed tokens. The supplied sheet for Something about love was inferred to be Ledger of Love from matching passages. Contextual replacements require passage support. The acoustic branch attaches occurrences to CTC emissions, retains unresolved words, and uses predicted sound cues to allow or veto spelling changes. ASR-only material remains visible. This is a hybrid prototype, with substantial dependence on ASR.

The comparison uses 24 provisional phrases derived from the manual labels before inspecting ASR. Some lyrics were seen during sheet identification. These are selected readable passages, not full-song transcripts. Count the longest ordered word subsequence and exact contiguous phrase presence anywhere in the clip. Extra output can be genuine neighbouring words. These numbers do not estimate WER or verify exact word timings.

| Branch | Ordered words / 164 | Output outside match | Whole phrases / 24 |
|---|---:|---:|---:|
| Greedy music ASR | 133 | 46 | 11 |
| ASR with sheet | 139 | 40 | 11 |
| Acoustic support with ASR and sheet | 138 | 41 | 11 |
| Exploratory fused-token splits | 141 | 41 | 12 |
| Exploratory splits with only sound-supported tokens | 99 | 20 | 2 |

The primary acoustic branch lost one ordered word to context alone. Across all clips it linked 194 of 309 words to complete acoustic support and left 115 as ASR-only. Ten clips produced no words. The two retrospective split hypotheses in T34 and T54 recover plausible multiword readings but were prompted by those cases. They need a fresh recording-level evaluation. The original eight possible lyric skips reduce to five on the alternate path. None is a confirmed omission. Two repeated ASR tokens and one possible prefix fragment in T25 remain candidates, with no evidence to confirm a stutter. No discarded sound is filled by extending another.

## Engineering handoff

The private directory runs/e13-recognition contains Clips.md, per-recording scores.json, candidate-layer.json and reference-layer.json. Keep references inaccessible to inference. Match by clip, never by event ID across layers. Both layers use integer local samples and an explicit rate. Reference master samples come from the frozen key. Occurrences keep IDs, start, nullable exclusive end, pitch shift, interruption evidence, duration state and optional class votes. The reference preserves the literal label alongside slash-separated parts, optional spellings, original captures, uncertainty and perceived source. Interpret slash parts as raw pieces only. CTC word windows are in local milliseconds and can straddle the cut. Each word links to zero or more occurrences. Both split and unsplit paths survive. Treat gaps as unknown. Do not copy predicted literals to production.

Next, train a joint start–release scorer over alternative pairings, evaluate missing-edge recovery separately and retain open ends. Test whether pitch-normalised features recover nasals and closures before adding lexical weight. Keep the primary results frozen. No recruitment or new full listening pass is required.

## Replay

From research/e13 on the research Mac, run `./replay_sounds.sh`. It validates the primary manifest, uses a new private SSD directory, rebuilds seven recording-level folds from cached observations, compares eight primary outputs and five follow-up outputs byte for byte, and runs nine tests. The optional `--extract` path also rebuilds detector and contextual ASR inputs from mounted stems and lyric sheets. The original extraction used the pinned local int8 model and no network. Use the existing environment indicated in HANDOVER.md. Exact hashes assume the same paths and package versions.

The protocol and preparation were committed at 9f78806. The learned source and reference inputs were locked before running the folds. Decoder and score digests were recorded separately before their respective runs. The primary implementation is at 3627e64. The retrospective plan is at b407921. Scripts read private data on the SSD. Raw labels, songs, decoder output, model inputs and identity mappings remain outside Git. Scikit-learn warns about the large number of literal string classes. That diagnostic intentionally treats the strings as categorical.
