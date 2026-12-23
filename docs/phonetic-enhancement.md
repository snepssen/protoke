# Timing enhancement and review

Phonetic Review can build a reversible overlay on top of the original ASR timeline. In Sync, open **Phonetic Review…**, select your lyrics and acoustic model, then enable **Reconstruct performed occurrences**. **Timing changes** groups suggested refinements, recoveries, substantial disagreements and unresolved regions. It shows the original range and both proposed edges. Approve an onset or offset individually, approve a recovered range as a pair, or approve visible local refinements within 100 ms. **Save Project Timing** makes reviewed changes available to [native preview and video export](phonetic-karaoke.md) through a separate `.phonetics.json` report.

A reliable word can expose acoustically supported syllable and phone ranges. Expand it in **Written words** or **Timing changes** to see an IPA preview when such ranges exist. The preview plays the word and highlights supported syllables on its sample clock. An unknown syllable keeps its absence explicit. Some words have no internal timing and use their ordinary word range. No proportional subdivision of word durations is used.

## Overlay semantics

`TimingEnhancer` preserves baseline ranges when there is insufficient evidence for a correction. ASR review status and confidence can accompany a baseline word. Verified and locked manual ranges are protected. An explicit untimed decision cannot receive an overlay placement. Some baseline edges already overlap. The overlay retains their exact values and constrains its changes relative to surrounding baseline and selected edges. The user can save approvals independently without silently editing the draft.

- The graded displacement prior ranks the same acoustic candidates with a logarithmic penalty. Its weight is higher when neighbouring phones support the ASR position. The score continues to distinguish longer relocations without a hard maximum distance. An audio-supported disagreement over 500 ms can become a review alternative. Large structural relocations remain for review.
- Independently selected onsets and offsets need evidence on the corresponding first or last phone. The normal window limits a supported onset change to 180 ms and an offset change to 160 ms. Positive overlap, short gaps between recognised phones, local structural agreement and neighbouring timings constrain the proposed range. Both edges share one 60 ms minimum for new or changed timings. A missing word needs strong ordered phones in a short region between corroborating anchors.
- Adaptive refinement shortens the search radius for short phones and closely spaced neighbours. The FFT uses a 5 ms hop. The IPA posteriors still represent a 20 ms grid. Voiced continuation after the final phone can support a larger offset extension when the spectral shape and local waveform periodicity agree. The measured cases still include long early offsets.
- Low phone coverage records incomplete recognition. Suspected truncation also needs strong recognition of the present prefix, missing terminal phones, a corroborated occurrence and an abrupt sustained energy drop. The `partial` occurrence in the new mode is a review proposal. Legacy reports retain the historical flag for reproducible comparisons.

## Independent phrase retrieval

The transcript path indexes normalised words across the whole recording, including spans covered by the primary alignment. A distinctive written line can match multiple observed windows with limited token substitution and ordered posterior corroboration. Explicit duplicate written lines remain ambiguous and receive no extra full-line inference from this path. A match can link back to earlier source material. Its occurrence ID and time range remain independent of primary word timing.

The acoustic path indexes short gain-normalised energy shapes every 4 ms and verifies a bounded set of candidates with local waveform correlation. Two separated landmarks in a coherent phrase must agree on lag. Transcript repetitions can also use acoustic landmarks to estimate their displacement. Local micro-chop checks use the existing bounded correlation and can flag low-gain copies as possible echoes. The index is linear in recording length. Pitch and rate modulation, overlapping voices, extended chorus retrieval and longer coarticulated fragments require further work.

## Local native IPA inference

Select a compatible Core ML model and manifest, or build the optional ONNX CPU backend and select a local copy of the pinned IPA ONNX file and vocabulary. The ONNX path checks both SHA-256 digests, uses the same window and cache architecture as Core ML, and works offline once the local assets and runtime are present. Files stay where you selected them. Clear the model field to remove the selection. The app does not download the model or install it into a model library. The pinned IPA network is a speech-trained research model. Production singing parity remains open. [ONNX Runtime Objective-C and Swift API](https://onnxruntime.ai/docs/api/objectivec/index.html) · [Pinned IPA model export](https://huggingface.co/onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX/tree/0c57084ff1713c6ab2edd62ff710176c705f2a27)

```sh
macos/onnxruntime-library.sh "$ORT_XCFRAMEWORK" libonnxruntime.dylib
export PROTOKE_ONNX_LIBRARY="$PWD/libonnxruntime.dylib"
macos/build.sh
protokealign infer --audio vocals.wav --model model_quantized.onnx --onnx-vocab vocab.json \
  --cache posterior-cache --output evidence.json
protokealign align --mode hybrid --displacement graded --repeat-search acoustic \
  --lyrics lyrics.txt --espeak "$(command -v espeak-ng)" --anchors anchors.json \
  --transcript observed.json --evidence evidence.json --waveform vocals.wav --output performance.json
protokealign refine --policy adaptive --report performance.json --audio vocals.wav --output refined.json
protokealign enhance --report refined.json --waveform vocals.wav --output overlay.json
```

The CLI accepts an optional baseline JSON object keyed by source word ID. A value carries `span`, `status`, `needsReview` and optional `confidence`. The accepted statuses are `asr`, `manuallyVerified`, `manuallyLocked` and `deliberatelyUntimed`. Use evidence-clock samples. Omit the span for `deliberatelyUntimed`. Ranged ASR anchors provide the default baseline when no explicit value exists.

## Reproducible evaluation

`capture_protoke_corpus.py` captures existing lyrics, archived-ASR draft provenance, an unchanged baseline decode and new same-stem Parakeet anchors into a private destination. It scores saved Sync edits only if their source hash and edit ranges still resolve. The separate `benchmark_timing_enhancement.py` reuses the captured posteriors and scores development and held-out collections. `benchmark_native_ipa.py` compares decoded sample clocks, frame posteriors and final alignment boundaries on the same recordings. The benchmark never passes manual evaluation ranges as hints. Mixing console diagnostics into the JSON result is avoided.

At a specified tolerance, the boundary intervention estimate counts one correction for each missing or incorrect onset or offset. The word estimate counts one correction for each word with either edge missing or out of tolerance. Net savings are the original ASR estimate minus the enhanced estimate. The benchmark also reports inherited versus new onset errors above two seconds, regressions on correct edges, recovery and adjacent review regions. The estimated review duration covers timed regions only. These estimates are separate from human editing time.
