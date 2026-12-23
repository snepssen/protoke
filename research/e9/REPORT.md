# E9 · What can Protoke hear inside a word?

16 December 2026 · Apple M1, 16 GiB · isolated local research

**Keep the qualified timeline.** An original-speed temporal network improved mean attack/release F1 from .673 to .805 on two unseen sung takes. It split 9 of 29 sustained vowels against zero for the deterministic baseline. Measured word fixes did not improve consistently. Use the microscope and the candidate overlays for investigation. Keep automated grapheme highlighting, silence snapping and retrigger grouping disabled.

[Protocol and gates](protocol.md) · [Measured results](benchmark.json) · [How to run](README.md) · [Follow-up design](followup.md)

## Why try boundaries first?

E1–E2 compared source and registration choices, E3 established dense overlap, and E4 found a large systematic onset bias. Correcting a clock convention can improve apparent timing without resolving a single internal transition. E5's IPA and character objectives reward lexical identity. The music CTC head routinely blanks non-lexical sound. Its token spike is a poor duration target. E5's unsuccessful slowed ASR pass did not test a different acoustic view as a boundary teacher. E6's high fragment discrimination assumed good cuts. Its centred window search knew where to look and changed both window and hop. E7's lag/anchor search inherited that localization problem. Counting mostly monosyllabic words rewards a constant answer. E8 selects lexical passages, leaving small events largely outside its objective.

E9 separates three questions. Can an unlabelled local change be detected? Does changing the time scale reveal evidence that survives a return to the source? Can a spelling graph explain these regions without making up cuts? A detector can succeed at the first and still fail at the last two. The 100 ms word metric cannot validate a 35 ms consonant.

### Inventory and method selection

| Source inspected | Reuse decision |
| --- | --- |
| media-preflight a812e89, analysis.py | FFmpeg ebur128, phase, silence and astats measurements precede SVG rendering. Useful for intake quality. Its one-second timeline discards articulation detail. No standalone F0 tracker found there. |
| stem-forge 85eaef0, worker/stemforge_worker/analysis.py and Sources/SFCore/dsp.hpp | NumPy block rFFT, seven-band levels, log-flux, masking, polyphase resampling and independent YIN. E9 imports pitch_track directly. Only this branch uses 16 kHz. C++ biquads, followers and transient shaper are portable candidates. The 100 ms mix report is too coarse. |
| voice-forge 8ac673d, VoiceEngine.swift and Export.swift | Timed Piper frames, word slots and export resampling independent of UI. Existing E6 Swift renderer produced four additional schedules at 22,050 Hz. A 256-sample schedule step is about 11.6 ms. |
| voice-core 2a59a2c, PiperModel.swift | Native ORT wrappers provide mono PCM, duration factors and optional extra outputs. No independent acoustic phone boundaries. |
| interpreter-forge 7d647c2, Audio.swift and Echo.swift | Device voice processing needs a wired playback reference. Text echo filtering addresses already decoded repeats. Neither safely removes a musical echo from a stem. |
| speech-core e691120, SampleBuffer and SileroVAD | Stable absolute indices despite dropping buffered audio provide a useful streaming pattern. VAD and 16 kHz microphone samples lose high bands and transient detail. |
| Protoke 98d10f8 | Native ChannelAnalyser has 32 kHz spectral analysis and 16 kHz pitch. Spectrogram and ArticulationRelease support local refinement. Reused the E3 clock and stems, E4 cuts, E5 scorer and hidden vectors, E6 takes, E7 run scorer and E8 native observations. The new shared numerical front end holds hop fixed while windows vary. |

The distinction between frequency drift and novelty follows the [SuperFlux study](https://phenicx.upf.edu/system/files/publications/Boeck_DAFx-13.pdf). We used independent bidirectional neighbourhood tests and a shape term. No reference implementation was copied. [Time and frequency reassignment](https://librosa.org/doc/main/api/generated/librosa.reassigned_spectrogram.html) gives an inspection view using time-weighted and differentiated Hann transforms. Reassignment can concentrate an isolated ridge while moving energy away from a noisy transition. We did not adopt synchrosqueezing or identify formants in overlapping voices. Inspect only smoothed envelope peaks at lower voiced pitches. No claim of increased acoustic resolution.

[Contrastive segmentation](https://arxiv.org/abs/2007.13465) suggests a next test of predictability changes in intermediate features independent of transcript. Test frozen local embeddings before training another encoder. E7 already tested final-state lag similarity. [Sound event teacher research](https://arxiv.org/abs/2306.06461) motivated explicit corroboration. Our small supervised transfer test is distinct from a full mean-teacher system. [SOFA](https://github.com/qiuqiao/SOFA) and [TIFA](https://github.com/openvpi/TIFA) have MIT source, require a phone order or pronunciation front end and offer useful forced-alignment checks on known lyrics. [TIFA releases](https://github.com/openvpi/TIFA/releases) and this [SOFA checkpoint](https://github.com/qiuqiao/SOFA/discussions/40) have noncommercial restrictions. Neither was added. Checkpoint-specific CPU memory and latency remain unmeasured.

## Comparisons

The protocol commit preceded training. Two NUS singers supplied up to 60 seconds each, one different singer set thresholds, and two more supplied disjoint test songs and paired reads. Only complete five-second blocks were used. This gives 120 seconds of test singing and 110 of reading. Speech is a connected-speech control. The early ten seconds per test take form the paired stretch subset. These are small samples with correlated edges, not population estimates. The E3 songs have all been inspected previously and are exploratory throughout.

NUS-48E is [research only](https://huggingface.co/datasets/guey-khala-mari/NUS-48E). Zhiyan Duan, Haotian Fang, Bo Li, Khe Chai Sim and Ye Wang, “The NUS Sung and Spoken Lyrics Corpus: A Quantitative Comparison of Singing and Speech”, APSIPA ASC 2013. No audio or learned weights in Git. These references and derivatives remain isolated from product distribution.

The original-rate front end measures local relative levels, four bands, mel envelopes, flatness, flux, shape, pitch and pitch differences. A convolutional network with 35,845 parameters, five symmetric layers and 32 channels predicts onset, offset, pause, repeated attack and frication scores. No spelling is an input. Peak separation is 28 ms within each edge type. Onsets and offsets may touch. Targets are softened near measured edges. Gap and repeat labels describe construction intent on edited fixtures. A noisy pause, closure or backing voice can defeat the distinction. Scores are uncalibrated. Low change during sustained voicing is continuity evidence. Separate calibrated closure, voicing, resonance and continuation probabilities remain open.

| Development window, ms | 2.75 | 5.5 | 11 | 22 | 44 | 88 | 5.5 + 22 + 44 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Sung mean F1 at 30 ms | .363 | .460 | .508 | .546 | .542 | .532 | .544 |
| Digital mean F1 at 10 ms | .645 | .660 | .630 | .645 | .330 | .123 | .628 |

The combined deterministic score barely differs from 22 ms on this singer. Long windows blur sharp changes. The model uses the three preregistered scales at about 2.5 ms hop. We have no learned single-scale ablation.

| Test condition | Onset precision / recall / F1 | Offset precision / recall / F1 | Split long vowels |
| --- | --- | --- | --- |
| Sung, deterministic | .731 / .623 / .673 | .709 / .640 / .673 | 0/29 |
| Sung, original-speed CNN | .795 / .799 / .797 | .838 / .789 / .813 | 9/29 |
| Sung, corroborated student | .821 / .734 / .775 | .855 / .746 / .797 | 4/29 |
| Sung, trained-view student, exploratory | .795 / .764 / .779 | .847 / .761 / .802 | 5/29 |
| Sung, voicing safeguard, exploratory | .835 / .742 / .785 | .892 / .741 / .809 | 5/29 |
| Spoken, deterministic | .572 / .602 / .586 | .575 / .644 / .608 | — |
| Spoken, original-speed CNN | .651 / .612 / .631 | .734 / .650 / .690 | — |
| Digital, deterministic | .475 / .872 / .615 | .418 / .761 / .539 | — |
| Digital, original-speed CNN | .731 / .793 / .761 | .710 / .770 / .738 | — |

Natural references use 30 ms. Exact constructed edits use 10 ms. Global one-to-one assignment prioritizes match count then distance. On singing the direct model missed 108/538 attacks and 113/536 releases, against 203 and 193. Its matched-only median errors were 5.0 and 5.5 ms, P90 13.7 and 15.6 ms. Conditioning on hits truncates errors. Reference precision is unknown. These numbers do not establish 5 ms phone accuracy. MPUR attack/release F1 was .795/.832 with 1/14 splits, JTAN .799/.799 with 8/15. On scripted negatives only the added echo caused an interior pair. A pure harmonic test understated the problem on real sustained singing. The original model and both students failed the sustain gate.

### Time expansion

Mean F1 with an unchanged original-speed model, mapped to original samples. Different subset from the full table above. Exactly the same four sung, four read and 21 digital blocks in the applicable rows. The compact JSON also gives deterministic results, all factors and processing orders.

| Input | Singing 30 ms | Read 30 ms | Digital 10 ms |
| --- | ---: | ---: | ---: |
| Original | .773 | .666 | .723 |
| 2× polyphase resampling | .641 | .595 | .619 |
| 2× transient-aware Rubber Band R2 | .630 | .611 | .299 |
| 2× WSOLA | .693 | .638 | .598 |
| 2× phase vocoder | .681 | .629 | .137 |
| 2× Paulstretch, 250 ms | .415 | .370 | .013 |
| 2× random phase, 24 ms | .531 | .598 | .460 |
| 2× feature interpolation | .664 | .642 | .650 |

The Paulstretch arm implements the core randomized-phase overlap-add algorithm with seeded phases and 50% overlap. It is not a bit-identical run of the [GPL application](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.h). At 2×, typical contributing spans were about 312 and 30 ms. The short window recovered some digital attacks. The long version retained 8/13 fricative starts and 7/13 ends against 12 and 11 originally. Both windows split all four long vowels in this subset. The best WSOLA singing result was .759 at 1.5×. Slower views can make local details easier to audition, but none passed the joint gate. Opaque and phase-history mappings have broad uncertainty. Poor timing could include a warp error. The results address boundary utility, not listening quality. Variable stretching remains untested.

The high-pass-only branch reached .784 sung and .709 digital. Noise reduction gave .758/.717, delayed prediction .740/.682, late-energy suppression .762/.706, harmonic isolation .744/.611 and the residual .572/.622. These are small signal-processing probes, not studio dereverberation. On the three constructed reference-leak examples, complex subtraction changed digital F1 from .667 to .767. That narrow control needs a real accompaniment reference. For noise reduction before versus after 2× short-window expansion the sung results were .564/.525 and digital .487/.503. No order recovered the original joint performance. Both orders were measured for all seven treatments where input permitted. Do not remove noise-like articulation simply to make the waveform quieter.

The first student saw original features and extra weight on 422/545 sung and 530/686 digital training edges supported by an original peak and two of three expanded views. It reduced splits and also reduced recall. In the follow-up, a separately trained filtered 2× WSOLA teacher provided 846 edges near original novelty and the training labels. Its student scored .790 sung and .757 digital, against .805/.749 direct. Both use supervised corroboration. Neither demonstrates unsupervised discovery. A larger run would need held-out cross-fitting, independent untreated labels and multiple seeds. A Numba cast warning occurred during phase-vocoder initialization. All measured feature matrices were finite and a second run reproduced all 43 conditions exactly apart from resource counters.

### Gaps, retriggers and spelling

The generator partitions source takes before augmentation. Each test take has seven sequences with 46–205 ms attacks and repeated, attenuated, distorted, delayed, overlapped, leaked and decaying variants. The local E6 renderer, existing English takes, Dutch spelling read with the English voice and separate eSpeak NG Polish and Spanish voices exercise different input. Internal synthesis token times remain estimates. An inserted zero interval can be filled by another layer.

| Inserted ms | 0 | 2 | 5 | 8 | 15 | 30 | 60 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Midpoint pause score above .5 out of 42 | 7 | 10 | 19 | 32 | 39 | 32 | 30 |
| Both adjacent edges found within 10 ms | 22 | 25 | 34 | 34 | 29 | 28 | 24 |

At zero the pause count is a false alarm. Two nearby estimates do not establish a gap narrower than the tolerance. Source positions and effects vary across columns. A true duration-response study should hold both fixed. The repeat head matched 108 of 147 constructed retriggers at 10 ms with 315 predictions. On eligible historic E6 fixtures the E7 overlap scorer found 5/5 runs with four off-reference detections and only two exact counts. Partial/chopped crops may contain additional real transitions. An extra peak within a crop is a false edit detector response, not necessarily a spurious phonetic event.

For the previously inspected Suno songs, adjacent learned attacks plus cached hidden-vector similarity found 3/7 development runs with two off-reference detections and 3/9 exploratory runs with four off-reference detections. E7 found 2/7 and 1/9 with zero and one off-reference. The raw repeat head produced 217 and 107 off-reference detections. The E7 scorer allows any overlap with 50 ms padding. No detected exploratory count was exact. In *Single File* the new search found four short pieces from 36.1825 to 36.455 seconds inside the longer missed stutter. It did not recover the complete performance. Check only that passage and the 60.18–61.83 s scat if a human must choose between deliberate retriggers and continuous articulation.

The spelling lattice allows skipped units, unknown extra regions, grouped consonants, several regions per vowel, silent endings and reduced alternatives for “and” and “the”. The scores use coarse manner cues, not a phone classifier. For a small oracle test, manually supplied spelling groups for 13 phone sequences and outer spans from NUS delimiters were used. 72 of 90 target groups had correct letter coverage and both edges within 30 ms, from 87 proposed links across 38 instances. All groups matched in 29 instances. This is conditional timing on selected known sequences with privileged word edges. The choices were made after seeing the inventory. They cannot establish spelling recognition accuracy. On one repeated five-group sequence the entire path shifted when an opening group was skipped. On the E3 native timeline just 18/1,616 words passed the heuristic group-candidate check, none in *Single File*. **Zero automatically approved words.**

### Word timing and deployment

| Frozen input or proposal | Dev fixes 100 / 200 | Exploratory 100 / 200 | Exploratory onset / offset over 100 |
| --- | ---: | ---: | ---: |
| E8 research | 394 / 187 | 241 / 90 | 55 / 179 |
| Qualified workflow native observations | 399 / 195 | 242 / 90 | 56 / 178 |
| Independent lead edge proposals | 401 / 195 | 240 / 90 | 55 / 176 |
| Existing separated vocal proposals | 399 / 195 | 245 / 90 | 58 / 179 |

Cached native and research E8 inputs have different reconstruction histories. Scoring uses E5 Hungarian matching and E3 conventions. Matched edge totals include similar words. Word fixes count wrong occurrences separately. No app re-recognition was needed. A ±90 ms search around each native edge rewards a directional pause contrast and penalizes displacement and competition. Endpoints remain independent and can overlap other words. Registered lead and htdemucs results disagree. Review effort and user editing time are unmeasured.

### Cost, licences and next test

CPU wall time and process high-water RSS from the local runs were 48.8 s / 840 MiB for direct plus first student, 64.2 s / 1,000 MiB for the follow-up, 108.9 s / 931 MiB for the 43 views and 37.5 s / 463 MiB for both E3 sources and scoring. Processes overlapped other checks. RSS excludes independent subprocess peaks. The run is about 99 MiB including about 90 MiB of NUS inputs. Each network file is about 145 KiB. No unbounded feature cache. The microscope retains six rendered responses, twelve detector blocks and twelve audio entries. Chromium tested sample stepping, selected half-speed playback, filtering, reassignment, zoom and JSON save/reload. A 32-sample view took 17 ms, a 12-second view 489 ms and a cold song change with reassignment 933 ms. These are observed timings, not guaranteed frame rates. Physical listening and Safari are unverified.

The lab uses existing NumPy and SciPy (BSD-family), SoundFile (BSD, libsndfile has separate LGPL terms), librosa (ISC), PyTorch (BSD-family with bundled notices) and Pillow (MIT-CMU). Version metadata is fixed in the benchmark. [Rubber Band](https://breakfastquay.com/rubberband/license.html) and [eSpeak NG](https://github.com/espeak-ng/espeak-ng) remain external research programs. Do not ship their code, the corpus, voice assets or these checkpoints with Protoke. No production dependencies were added.

**Next experiment:** hold out new singers and a dense generated song. Compare direct training with a continuity loss penalizing peaks inside long annotated phones, using hard negatives from glides, breath and actual reverberant tails. Measure split risk per singer, fricative recall and full-run counts with unchanged thresholds. Require the original sustain and word gates before integration. A successful implementation could stream source-rate FFT blocks, a pitch-only downsample and a tiny convolution in native C++ or ONNX Runtime. Retain the existing master-sample timeline with separate manual locks, detector provenance and review status. Keep the 587 MB encoder out of this lightweight path unless hidden states already exist. Obtain training rights and establish native feature and prediction parity first. No acoustic-core extraction in E9.

## Verification record

Both 43-condition sweeps produced identical scores. All 82,374 recorded peak estimates were inside their logged source intervals. The nine research regression checks include a 15.12 kHz tone, exact synthetic gap arithmetic, mapping an impulse through overlap-add and resampling, lock preservation and zoom-invariant detector scores and processed audio. The project release check ran 278 tests with one skip. E3 annotation digests, E7 frozen artifacts, both E8 timelines, the qualified executables and the signed release archive matched the starting hashes. The original bundle passed strict code-signature verification. No source media, manual timing or production implementation changed.
