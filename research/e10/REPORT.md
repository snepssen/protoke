# Protoke E10 · Acoustic continuity and visor review

## Decision

**Keep the timing engine and word timeline unchanged.** The new continuity head catches many false splits, including a striking example in Verdict Garbage. Its largest cost is swallowing genuine voiced changes. The recovery lattice helps when a local peak disappears, but actual recognised word spans defeat both spelling methods. Use these channels in the local reviewer only. No automatic highlighting, model export, production packaging or acoustic-core extraction.

**The profile correction is an independent integration candidate.** It uses existing geometry and timing, fixes an observed transition and has deterministic native frame evidence. It is committed on the isolated branch. The installed application is unchanged. The research expression, light and groove controls still need perceptual review and longer performance tests.

See [review instructions](README.md), [protocol](protocol.md), [configuration](config.json) and [benchmark](benchmark.json). The SSD snapshot includes Review.html, transition.mp4, the per-passage movies and full numerical records.

## 1 · Does the sound continue?

An extra voicing veto would erase the distinction between adjacent voiced phones. I tested one small, symmetric temporal convolution with two auxiliary edge outputs and an explicit continuity score. Its target is the interior of a non-pause phone at least 35 ms from either end. Inside annotated vowels lasting at least 350 ms the two edge losses receive six times their ordinary weight. The score is a sigmoid estimate, without a separate probability calibration study.

Inputs include E9 original-speed features, gain-normalised mel envelopes, their values near ten harmonic multiples of estimated F0, harmonic and envelope changes, pitch change, voicing persistence, local energy dips and amplitude autocorrelation at four lags. This approximates a pitch-normalised envelope. It cannot track individual partials reliably through octave mistakes. The two edge streams combine 85% frozen direct and 15% auxiliary evidence, attenuated by up to 65% according to continuity. Pause, repeat and frication retain E9 scores. The measured difference includes both training data and model changes. No separate causal effect can be assigned to any feature.

I reused the frozen E9 direct detector, thresholds, spectral code, takes and scoring. I recomputed original-speed frames for the additional context. The new training singers were NJAT and MPOL alongside ADIZ and JLEE. Development used KENN and PMAR. The 14-epoch pilot took 30.8 seconds including preparation and development scoring. Development selected 0.55 with mean F1 0.781 and 8/65 splits against direct 0.747 and 23/65. Thresholds were fixed before testing.

### Natural sung edges within 30 ms

Each triple is precision / recall / F1. Matching is one-to-one. Splits count vowels at least 350 ms long with an edge more than 50 ms inside both ends. Merges are annotated adjacent voiced junctions with neither edge matched. This proxy includes vowels and common sonorants.

| Set | Method | Attack | Release | Mean F1 | Splits | Merges |
|---|---|---|---|---:|---:|---:|
| E9 | Deterministic | .731 / .623 / .673 | .709 / .640 / .673 | .673 | 0/29 | 136/238 |
| E9 | Direct | .795 / .799 / .797 | .838 / .789 / .813 | .805 | 9/29 | 68/238 |
| E9 | Safeguard | .835 / .742 / .785 | .892 / .741 / .809 | .797 | 5/29 | 100/238 |
| E9 | Continuity | .859 / .749 / .800 | .926 / .746 / .826 | .813 | 4/29 | 89/238 |
| New | Deterministic | .675 / .596 / .633 | .655 / .585 / .618 | .626 | 9/113 | 245/378 |
| New | Direct | .769 / .722 / .745 | .779 / .735 / .757 | .751 | 47/113 | 147/378 |
| New | Safeguard | .850 / .657 / .741 | .868 / .666 / .753 | .747 | 26/113 | 211/378 |
| New | Continuity | .873 / .662 / .753 | .887 / .657 / .755 | .754 | 15/113 | 193/378 |

Voiced junction recall fell 8.8 and 12.2 percentage points against a maximum permitted loss of five. Both sets fail despite lower splitting and both recalls remaining above the pooled deterministic baseline. At 50 ms the old/new mean F1 results are .848/.781 for direct and .852/.781 for continuity. Small F1 changes across six singers provide little evidence of a general gain.

| Singer | Direct → E10 mean F1 | Direct → E10 splits | Vowels |
|---|---:|---:|---:|
| MPUR | .813 → .842 | 1 → 1 | 14 |
| JTAN | .799 → .793 | 8 → 3 | 15 |
| SAMF | .704 → .729 | 14 → 2 | 39 |
| MCUR | .790 → .784 | 1 → 0 | 20 |
| VKOW | .681 → .746 | 22 → 6 | 38 |
| ZHIY | .765 → .737 | 10 → 7 | 16 |

- On old/new singers, fricative onset recall changed from .862/.803 to .846/.764 and release recall from .875/.789 to .766/.719. Stop-phone onsets are a closure proxy. Direct found 55/71 and 103/140, continuity 54/71 and 94/140. Independent glottal or oral closure times were unavailable.
- Long diphthong splits fell from 4/11 to 2/11 and 15/35 to 6/35. Read speech mean F1 fell from .660 to .629. Training more real sung junctions, especially soft sonorant entries and short codas, is a higher priority than adding more digital cuts.
- At 10 ms on Voice Forge constructions, direct and continuity mean F1 were .750 and .741. Repeated attack recall fell from .755 to .694. Both sides of positive constructed gaps were found in 174/252 and 158/252. E9's unchanged repeat classifier alone matched 108 of 147 true repeats from 315 proposals, only .343 precision. These are digital cuts before processing. Separate 5/10/20 ms dry, delay, distortion, overlap, leakage and tail results are in continuity.json.
- Among 11 synthetic sustained controls, direct split three and E10 split two. The distorted warble improved. The echo and leaking warble still failed. Neither split the steady, vibrato, glide, clean warble, tremolo, harmonic-balance, decaying or backing controls. Synthetic success cannot validate sung transitions.

The added head has 19,635 parameters and occupies 84,085 bytes alongside 35,845 parameters and 148,453 bytes for direct. A five-second feature block took 1.90 ms direct or 5.60 ms combined on the M1 CPU, averaged over 30 calls after feature extraction. Evaluation peak process RSS was 427,098,112 bytes. Four new minutes took 3.87 s for observations and competing detections, excluding metric aggregation, training and ASR. No ONNX experiment followed the failed gate.

All 14 added source files were checked against [new.sha256](new.sha256). Training, development and test identities were assigned before augmentation. Each take contributed up to its first 60 s in complete five-second blocks. These additional singers are within the same [NUS-48E research corpus](https://huggingface.co/datasets/guey-khala-mari/NUS-48E). Keep its audio, review excerpts and derived weights private. Green Aura was an additional generated mix with no previous local report identified. Its prior inspection history cannot be certified. No new independently annotated generated song was available.

## 2 · Recovery and performance reconstruction

The comparison holds E9 direct probabilities fixed to isolate the lattice. High acoustic peaks enter first. A weaker candidate set also uses pause and frication changes, voicing transitions and original spectral shape. Each path can consume, merge, split at a supported secondary edge, omit a symbol or retain an unknown observation. Score components include duration, independent boundary support and broad sound compatibility. A reverse suffix pass constrains a forward two-best search. This is bidirectional scoring on the same evidence. Neither direction supplies independent labels.

Each good group needs the supplied spelling at the right character offset and **both** edges within 30 ms. The 13-entry inventory is small and deliberately selected. The native run passed unhinted local MLX Parakeet words through packaged protokealign perform with the pinned music model. Matching uses cleaned identical spelling within 500 ms of onset. Missed recognitions remain in the denominator. The recovered timings do not cross five-second analysis blocks. No condition refines the outer prior. The controlled shift moves both word edges 40 ms later. The missing test masks direct edge scores within 25 ms of the first E9 interior candidate while retaining the spectrum.

| Reference | Condition | E9 good | Anchor good | Words with cascades, E9 → anchor |
|---|---|---:|---:|---:|
| Original | Known word edges | 72/90 | 76/90 | 6 → 4 |
| Original | Masked peak | 36/88 | 49/88 | 24 → 18 |
| Original | Shifted word | 26/90 | 19/90 | 16 → 22 |
| Original | Recognised, 30/38 words matched | 29/90 | 24/90 | 11 → 13 |
| Additional | Known word edges | 45/51 | 47/51 | 3 → 2 |
| Additional | Masked peak | 22/49 | 33/49 | 13 → 8 |
| Additional | Shifted word | 11/51 | 3/51 | 14 → 22 |
| Additional | Recognised, 22/25 words matched | 13/51 | 11/51 | 13 → 13 |

A cascade is at least two consecutive failed links in a word with any proposal. In the original masked test, final-group reacquisition after first-group failure was 5/7 for E9 and 2/3 for the new path among eligible words of at least three groups. The new masked set had just one eligible E9 failure and none for the new path. These counts cannot establish a recovery rate advantage.

**The original MPUR failure remains informative.** At 21.324 s E9 skipped p. The new top path introduced a weak interior cut and also scored 0/5. Its second path recovered p and i. The annotated final ng lasted about 24 ms and its strongest edge lay close to the right exclusion margin. In a separate post-hoc case study I allowed a short terminal candidate, located the stop release from the front and a later vowel from the back, then interpolated one interior position from the two duration priors and refined it on the original envelope. This recovered p, i and ng. The u/l junction was 34.8 ms early. The second occurrence retained 5/5. These two inspected words are excluded from any claim about that intervention generalising. See bridge.json and the review table.

On actual native spans the stricter candidate filter selected 15/90 groups on the original singers with 8 correct, and 18/51 on the new singers with 4 correct. E9 selected 20 and 22 with 9 and 5 correct respectively. Neither approaches 95% precision at 50% coverage. In the separate E3 replay each filter flagged 18/1,616 words, with no assertion of identical membership or correct group boundaries. The native input digest stayed unchanged and no word was retimed. Zero timing changes are an invariant of this read-only experiment.

### Authored and performed lyrics

The graph accepts a token scale and supplied heard tokens. It matches, skips, inserts, records unidentified events and links a repeated run back to one or more previous authored positions. Tests exercise sounds through sections, including omissions, paired repeats, insertions, unknowns and reconnection. These are discrete graph tests. The graph does not transcribe invented sounds or discover all repeat scales unaided. Separate acoustic comparisons use 60 ms and 190 ms phase-sensitive fragments and multi-second log-mel line templates.

For The Courtesy Forecast I listened to the registered lead, backing and master. The four authored lines are preserved verbatim in chant.json. Its performed sequence has five occurrences with the confirmed repeat pointing to line four. The display stays authored. The converter futhardas.py maps spelling through reversed runic correspondences and includes glides, doubled letters and cluster handling. I tested th, sh, ng, vowel runs and alternative collapsed doubles against the supplied pronunciation. The underlying Hungarian was never treated as sung lyrics. Two alternatives per timed line are saved. They have no independent phone reference.

The passage enters near 292.26 s. Listening estimates for the next entries are 295.20, 298.14 and 301.12 s. English resumes at roughly 304.12 s in this asset. The final three-second lead template was compared with the whole song on three lanes at five durations from 80% to 120%. At the template position, mean normalised similarities were 1.000 lead, .862 backing and .766 master. The best lead candidate starting in the next five seconds scored .108. Other adjacent line controls were .055, .274 and .249. The best non-overlapping lead search elsewhere scored .471 at 294.36 s, overlapping the earlier chant. An inserted digital copy scored 1.000 at 304.12 s. There is no convincing distinct second location. The repeat remains user-confirmed with **null timing**. A different take or overlapping part could change this result.

### Timeline extension

Each optional *.layers.json sits beside Acoustic Performance Timeline V2. Nothing changes in the production contract. Link by the source identity and sample rate. The local case key locates the registered asset in the experiment. Bounds are half-open integer master samples at 48 kHz. A source excerpt's origin is explicit. Language may be absent, a supplied sequence, or a link into authored and performed occurrences. Articulation spans, attack and release candidates, expression samples and display intent are independent. Expression stores pitch, level and continuity at approximately 10 ms. Frames are sampled independently at 30 fps. Untimed or uncertain links can stay unresolved. No sidecar is applied to an editor project.

## 3 · Resting-mouth correction

The original lyric and untimed-vocal key generators targeted a generic mouth. A second idle fade later pulled that pose toward the selected profile. Open apertures ignored skew, the final pose lost sharpness, and the editor cycle used generic endpoint widths and per-pose panel bounds. I captured the original ASS and emitted continuous pose values before editing. The test profile is a constructed left-up, right-down smile with skew −.95, not an edit to a saved character.

At 1.10 s the original nearly closed mouth had skew −.19. It reached −.95 at 1.50 s. Direct profile interpolation gave −.93 at 1.10 s. The first fully settled emitted pose was at 1.167 s. Long gaps and vocal-only entries use the selected endpoint. Short glides, ready poses and deliberate mm closures remain distinct. The editor and export use the same fixed grid and endpoint geometry. A separate moving test found three translation mismatches at neighbouring event joins, up to 6.70 px at 1080p. Sampling the existing movement at the shared time with continuous idle gain reduced that result to zero. See transition.mp4, before.json, after.json and seams.log.

A second reproduction placed untimed vocals 20 ms after a lyric. The combined track still had obsolete rest keys at 1.00 and 1.14 s, interrupting a note which began at 1.02 s. Rest markers inside continuous performance runs are now removed. A regression test follows the note through the next lyric every 10 ms and verifies the later return to the profile. Replaying the original and corrected ASS captures after this fix gave identical files to the measured before and after pair respectively.

## 4–5 · Expression, light and groove

The prototype uses the existing face, discrete 54-column panel and native ASS visor renderer. It accepts reliable existing viseme timings when supplied. These examples use experimental acoustic evidence plus optional listening cues. A quiet compact whistle, hum, nasals, plosive, frication, affricate, whisper, breath, vowel, rapid retriggers and gaps have known synthetic roles. Song-specific hints are visible in articulation.py. They are illustrative, especially the sustained vowel and the written firework sequence. There is no trained whistle or phoneme classifier here.

The active gate combines smoothed level, frication, pause evidence and hysteresis. Short gaps preserve the preceding shape or form a closure. A register change alone does not reset the mouth. The chosen 180 ms hold and 32 ms smoothing reduced total aperture travel in the yodel from 6.69 to 3.70, compared with 1.47 under the slowest setting. Chant returns to rest fell from nine to one. The slowest setting merged one synthetic pause. The middle setting trades some fast response for stability.

A bounded mouth-only light layer uses energy, attack, release, continuity and pitch contour. Hums add a travelling accent. Tested control limits include a 0.06 maximum change per frame on the base light and a separate brightness ceiling. Reduced motion disables movement and travelling highlights and fixes base light, with identical mouth geometry throughout the control. This is an engineering check, without a clinical photosensitivity assessment.

The established HeadMotion.at path combines sway, drift, breath, tilt and beat nod. The implementation is not a literal geometric figure eight. It stays intact. The experiment drives its phase from smoothed accumulated beats and scales it from rhythm confidence, structure, continuous master and vocal activity, bass and transient density. The synthetic dynamics envelope is scripted. Real excerpts use full-song analysis. Motion cannot retime the mouth.

## 6 · Visual and acoustic inspection

| Passage | Observations and limits |
|---|---|
| Single File, 58.8–63.8 | 30 direct attacks became 18. Abrupt pitch changes alternate with repeated dips. The face keeps a non-lexical shape through many register changes. Some fast articulations may be lost. |
| Maybe One More, 121.6–124.25 | Noise starts near 121.81. Pitch becomes sustained near 122.5, peaks around 980 Hz and falls toward 620 Hz by 123.5. Bursts at 123.595 and 123.718 plausibly mark the termination. The detector missed the internal noise-to-tone transition as an attack. Fssss, pheew and BANG are supplied cues. |
| Maybe One More, 195–205 | 40 attacks became 23. Roughly .32 s spacing precedes a pitched stretch around 199 s and a gap near 202.8. Backing rises around 203 s. The best 60/190 ms waveform matches were .579/.436. No near-identical copy was established. Processed repeats remain possible. |
| The Courtesy Forecast, 289–312 | The fixed panel stays active through most of the chant. The extra line has no assigned mouth interval. See the separate template comparison above. |
| Verdict Garbage, 207–217 | Possible initial frication near 208.74 and a sustained entry around 208.91. Between 209 and 215 direct produced 21 attacks and 22 releases, E10 zero attacks and one release. The cue holds aperture .86 while pitch and level vary. Level decays from around 214.8 through 216.6. A separate terminal consonant is uncertain. |
| Poor Decision, 40–49 and 196–205 | Rapid eeps show repeated dips. The later objections include other sounds, including bright eeps, so the broad rounded hint is overly coarse. The model found 14 attacks there against 29 direct. The first fast objection run is visibly under-segmented. Cached 44.1 kHz vocals were resampled to the 48 kHz master clock. |
| Green Aura, 41–49 | The mix contains clear sung words. The estimated pitch often disappears and the fallback face changes too little. Six E10 attacks versus eleven direct cannot measure accuracy without references. |
| Synthetic, 0–14 | The whistle is compact, humming mostly closed and the vowel stable across amplitude changes. The rapid control holds articulation across short dark gaps. Compare geometry-only, dynamic and reduced modes. |

Chrome exercised all 11 selectable modes, frame stepping, chart seeks, playback, alternative words, transition playback and the E9 deep link at sample 2,822,400. The three automatic disagreement windows begin at 214.25 in Verdict Garbage, 203.75 in Maybe One More and 199.75 in Poor Decision. The reviewer uses plotted leads and the master audio. Inspect the E9 detail for a full spectrum. Observations above combine listening, plots and sampled rendered frames. They are not independent linguistic labels or user preference ratings.

All 48 sampled seek frames matched the sequential raw BGRA frames byte-for-byte, before H.264 compression. FFprobe verified frame counts and audio durations within one frame. Three 1080p Metal runs per clip with raw output discarded gave median native render rates of 1,138 fps before and 1,279 after on the same fixed-head transition. The fixed version emitted 51 events versus 82 and uploaded 16.32 MB versus 27.54 MB. Asset and atlas bytes rose from 4.33 to 4.98 MB. The different experimental yodel scene reached 808 fps. These short single-layer tests exclude encoding, load time and long production compositions. No cross-platform GPU, full-project editor playback, display latency or distribution qualification was performed.

The release check ran 286 tests with one skip. Five E10 tests passed independently. The E9 input and result manifests, production binaries and packaged archive verified against their original hashes. All research stays local. The next modelling test should focus on missed voiced junctions and uncertainty in the outer word edges before any further integration.
