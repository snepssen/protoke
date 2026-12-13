# Performance-aware phonetic review

The fourth-pass overlay, phrase retrieval and native ONNX workflow are described in [Timing enhancement and review](phonetic-enhancement.md).

The performance experiment adds an occurrence timeline to the existing phonetic report. The timing editor, native Core ML loader, posterior cache and original CTC mode retain their existing entry points. The report keeps the original lyric source and pronunciation variants. The new optional performance section has its own occurrence IDs, which are deterministic within a report and independent of lyric IDs. Every occurrence can link to several written words or carry an empty source mapping.

In **Sync → Phonetic Review…**, enable **Reconstruct performed occurrences**. The report offers written-word and performed-event views. Expand a written row to see original ASR, proposed and selected ranges, alternative paths and repeated links. Mark occurrences in the performed-event view to save a curated set in the exported report. The selection applies to the report. Sync timing files and rendering continue to use their existing interfaces.

## Reconciliation

1. The original CTC path supplies the global comparison and a fallback candidate. An ordered local posterior search assesses pronunciation variants and tests ASR hints. Weak hints stay soft. A regional pivot needs ordered phone evidence plus a second nearby corroborated word. Actual editing locks remain hard bounds.
2. Regional search limits candidates around a validated ASR onset and its end, or between two nearby pivots. It keeps the global candidate visible for inspection. Local pronunciation alternatives compete by ordered phone coverage and posterior support before the regional pass. This uses a bounded per-word variant selection, with one pronunciation passed into each regional CTC decode.
3. A twelve-state beam over word occurrences picks a chronological primary path with explicit skips. It ranks candidates by phone coverage, mean log score, anchor agreement, and a penalty for long gaps between distinct phone emissions. Long continuous phone spans have a separate role. Missing phones, rejected global locations and plausible alternatives remain inspectable.
4. The hybrid projection can use a corroborated ASR range or a supported phonetic range close to that ASR hint. A word with no usable ASR needs strong phones inside a tightly bounded region. Conflicting candidates can abstain. Candidate placement, acceptance and review counts are separate. Accepted ranges are still proposals within Phonetic Review.
5. The occurrence timeline adds unmatched acoustic evidence and may link short digital copies to written locations. It uses sparse waveform similarity on the first derivative, then full-resolution correlation with limited fractional phase recovery on shortlisted positions. The local search is bounded around each labelled word, and the line check requires two separated landmarks agreeing on a lag. Low-gain copies remain possible echoes. For an optional observed transcript, a lexical repeat or clearly supported extra word also needs ordered phoneme evidence. The report has no automatic rule claiming silence, backing vocals or an omission where the evidence is merely incomplete.

The window for a corroborated word begins up to 550 ms before its ASR onset and runs through its estimated end plus 450 ms, with a minimum search to one second after onset. An unanchored word can inherit the preceding validated end minus about 143 ms and the following validated onset plus 125 ms when the structural gap is at most 12 seconds. In the hybrid, acoustic and validated ASR onsets must agree within 280 ms. Without its own ASR hint, an automatically selected phonetic word needs two nearby pivots within 2.5 seconds and at least 80% phone coverage. These are engineering thresholds. They do not represent calibrated probabilities.

Native probes use posterior frame samples on a shared song clock. The repeat detector does not require full-song pairwise matrices. Its strict waveform test is designed for near-duplicates and scaled copies. Rearticulation, pitch or time modulation, reverb, spectral filtering, and strongly overlapping backing voices require further validation. Gain on its own cannot establish that a copy is an echo.

The onset-only, offset-only and selective spectral modes record the original, proposed and selected phoneme edge with an explanation. Selective onset refinement preserves continuous voiced articulations. A stable low-flux, low-frication body after the CTC emission can be offered as a sustain extension for review. These estimates use spectral stability and RMS, with pitch, harmonicity and reverb separation still open. The spectral candidate remains inspectable alongside the earlier hybrid decision.

## CLI and diagnostics

```sh
protokealign align --lyrics sung.txt --overrides pronunciations.json \
  --evidence evidence.json --anchors anchors.json --mode hybrid \
  --transcript observed.json --waveform vocals.wav --output performance.json
protokealign refine --report performance.json --audio vocals.wav \
  --policy selective --output spectral-review.json
```

The optional transcript is an array of objects with `text` and `span` fields. A span has integer `start` and `end` in the evidence clock. A ranged ASR hint adds optional `endSample` to the existing `sample` and `weight`. The optional waveform file must already align with that clock. A direct Core ML run can prepare the waveform from its selected mix or stem.

The four experimental modes make ablations possible. `performance` enables the bounded outer graph. `regional` adds context-validated windows. `repetitions` adds waveform and transcript-repeat candidates to the regional run. `hybrid` reports the accepted choice separately from the graph proposal. Display projections represent written lyrics, repeated highlights, reconstructed text, a curated occurrence set and glitch cues without depending on typography.

Capture a baseline using the existing projects benchmark with `--stems-only --same-audio-asr --capture "$CACHE"`. The snapshot includes frame posteriors, input text, automatic ASR and scoring references. Keep captures local. The performance runner uses the captured posteriors so that variants share the same inference. Inspect the old errors before comparing new reports.

```sh
python scripts/inspect_phonetic_failures.py "$CACHE"/*/stem > failures.json
python scripts/benchmark_performance.py --binary "$PROTOKEALIGN" --espeak "$(command -v espeak-ng)" \
  --refinement-ablation --reports reports "$CACHE"/*/stem > metrics.json
```

Generate controlled recordings by passing the original Voice Forge WAV and frame reference into `make_performance_fixtures.py`, followed by `prepare_performance_fixtures.py`. The nine cases cover exact performance, faulty ASR, word and line edits, two repeat delays, variable crop counts, echoes, modulation, a lengthened body and truncation. The transformation manifest records gain, filtering, gating, distortion, variable playback rate and sample mappings. The fixture annotations describe the transformed recording. The runner checks source identity and onset tolerance, checks the extra word's text when annotating it, records matched onset and offset errors, and scores explicit omissions separately. Missing annotation from the real songs does not count as a false prediction in occurrence scoring.

The primary benchmark remains the six existing hand-timed stems. The priority three songs supplied the failure analysis, and comparisons can separately aggregate the other three. All six contain a selected group of manual word edits. Independent whole-performance annotations for those recordings remain unavailable.

## Third-pass results and open work

On the six stems the old hinted decoder placed 749/824 reference words, with 29 onset errors above 10 seconds. Regional reconciliation proposed 413/824, with seven above 10 seconds. The hybrid accepted 144/824, compared with 71 unflagged from the old decoder. Median onset and offset errors on those 144 were 56.0 and 56.7 ms. P95 was 227.7 ms for onset and 252.1 ms for offset. Two accepted offsets exceeded 500 ms. Two words absent from Parakeet were recovered within 100 ms through hybrid acceptance, compared with 50 regional proposals and 88 old hinted placements. Review load remains high.

The controlled speech fixtures recovered 10/10 explicitly removed words and 5/8 additions, with two false additional-word predictions. They recovered 3/12 extra repeats and the one artificial echo. Both exact phrase-copy fixtures were missed. The truncated word was detected, alongside 62 partial-word flags for complete words. Treat partial status as a prompt to inspect missing phonetic evidence. A distorted-copy fixture recovered one of five chops. A sustained word's phonetic end was 144 ms early, while the accepted ASR end was 587 ms early. Selective refinement preserved the phonetic offset in that example. The fixtures and six-song study are development evidence, with held-out performance and confidence calibration still needed.

The next evaluation needs independently annotated sung excerpts with natural and modulated repeats, overlapping vocals and unambiguous onset and release ranges. Priority work is recovering phrases that overlap a proposed primary path, testing spectral or posterior similarity under pitch and rate changes, separating partial articulation from incomplete recognition, and using voiced continuity to reconsider an ASR endpoint. The display projections are available for experiments while rendering continues to consume the existing timing files.

## Native inference feasibility

The research model remains the pinned int8 ONNX Wav2Vec2 IPA model. A standalone native CPU probe used Voice Forge's local Objective-C bindings and ONNX Runtime 1.24.3. On the same normalized 16-second speech window, Python ONNX Runtime 1.32.0 and native Swift both returned `[1, 799, 392]` scores. They disagreed on the highest-ranked label at one frame. Mean and maximum absolute logit differences were 0.074 and 1.505. This establishes that the local macOS runtime can execute the model. Boundary parity across recordings and conversion to a production Core ML model are open. [ONNX Runtime Core ML provider](https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html)

The bounded time-based approach can be compared with CTC segmentation and independently evaluated waveform similarity methods. [CTC Segmentation](https://arxiv.org/abs/2007.09127) · [Waveform similarity overlap-add](https://www.isca-archive.org/eurospeech_1993/roelands93_eurospeech.html)
