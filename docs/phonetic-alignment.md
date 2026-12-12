# Protoke phonetic alignment

## Current studio architecture

This work starts from commit `54ed414`. The macOS studio targets macOS 14 with Swift 6. `ProtokeMac` owns the SwiftUI workflow and AVPlayer. `ProtokeCore` shares the typed studio API, timing draft, palette and backend launcher with the GTK studio. The private, authenticated loopback service in `app.py` still owns most preparation and export. It prepares tracks on workers, with an interruptible subprocess for the native Mac client. The existing renderer generates ASS from prepared lyric words, then uses FFmpeg and libass. Live SwiftUI preview uses the prepared layout and coarse acoustic visualisation.

Preparation resolves companion files through `track_assets.py`. It reuses `<song>.words.json` or `<song>.json`, optionally finds a matching MacWhisper database entry, then uses the selected transcriber. The registry includes MLX and ONNX Parakeet, MacWhisper via `mw` and Faster Whisper. This checkout has no separate Scribe adapter. `lyrics_align.py` reconciles normalised text with reference lines and marks uncertain words for manual Sync. `lyric_sync.Draft` holds edits in `<song>.sync.json` under a hash of the prepared reference and timing data. A manual decision can leave a word unhighlighted. A timed manual decision must fit between reliable neighbours.

Studio preparation generates temporary PCM for playback, prefers an available or separately produced vocal stem, and carries a mix envelope, vocal envelope and visual spectrum in the prepared track. Those are display summaries. The alignment experiment decodes the chosen audio independently through AVFoundation so it can retain sample positions and full-resolution model output. In-app inference prefers the prepared stem and assumes that it shares the mix origin. The command line can take a signed stem offset when that relationship is known. Encoder delay and stem extraction delay still need validation on real examples.

## Implemented review path

- `ProtokePhonetics` is a Foundation-only Swift library. It retains the full lyric source, UTF-16 grapheme spans, deterministic IDs within a lyric revision, per-word language and pronunciation variants, explicit syllable and nucleus structure, and independently placed unassigned acoustic evidence. Word and line sample spans are derived from aligned children or an authoritative word lock.
- `ProtokeAcoustics` prepares mono PCM at the model rate, retains silence, and stitches overlapping Core ML windows. Window context, bin origin, hop and vocabulary come from an explicit local manifest. Equivalent Unicode labels are merged by adding their probability mass. Inference is cancellable between windows, and its cache key covers the mix and stem bytes, signed stem offset, model checksum and version, preprocessing, and compute mode. Lyrics and ASR anchors are excluded from that key.
- The reconciliation pass is a monotone CTC-style dynamic program. It can skip unsupported or weakly supported phones, leave unmatched vocal frames unassigned, and search the complete posterior timeline. ASR contributes a bounded soft score near a word onset. Locks constrain neighbouring phones. The current pass keeps one path and uses the first supplied pronunciation. It reports other supplied pronunciations and competing frame labels for inspection.
- Local refinement is a separate, optional Accelerate pass. It compares short-hop RMS, flux and high-frequency energy near both phoneme edges, protects locks and preserves the coarse span on every moved phone. It keeps existing edges when the local score is weak. Its default 5 ms hop describes analysis spacing. Sustained vowels can extend well beyond the ±150 ms search.
- In macOS **Sync → Phonetic Review…**, select plain UTF-8 sung lyrics, a local Core ML model and manifest, and an external eSpeak NG executable or a pronunciation override file. If preparation proceeds straight to **Review & Export**, open **Details → Inspect Timing** for the song first. The panel reports unresolved words, unsupported phones, weak recognition and ASR disagreement. Expand a row to inspect syllables, nuclei and phones. Time buttons seek the existing waveform. **Save Report…** writes a separate versioned JSON report. Sync uses verified manual word timings as locks when the supplied word sequence matches the prepared song, and the experiment never writes to the existing transcript or manual edits. Existing rendering still uses its word timing workflow.
- Default eSpeak syllable grouping is heuristic and its display mapping is whole-word. An override can attach precise or multiple grapheme ranges, define the nucleus, carry stress, and mark a token as a vocal effect. User-defined variants can distinguish written `phew` and `pheeeeeeeeeewww`. Automatic performance-specific classification of those effects still needs recording-based evaluation. The report stores log posteriors and timing resolution separately and uses review reasons instead of accuracy percentages.

## Running locally

Build and print the available commands.

```sh
swift run --package-path macos -c release protokealign --help
```

Generate stable IDs and pronunciations. The plain lyric input should contain sung text, including any punctuation or exaggerated spelling to retain. The override map uses the source word ID, for example `"0:4"`. Each entry can set `language`, `variants` or both. Each variant contains `syllables` and optionally an `event` such as `"sibilance"`. In a syllable, `nucleus` is the zero-based phone index. A phone has a `symbol` and `display`, an array of absolute UTF-16 ranges `{"start":0,"length":4}`. An empty `display` is valid for an unmapped phone.

```sh
swift run --package-path macos -c release protokealign lyrics \
  --lyrics sung.txt --language en-us --espeak "$(command -v espeak-ng)"
```

The version 1 Core ML manifest needs `model` with `id`, `revision`, `license`, `languages` and `tokenKind` set to `"phoneme"`. Include `modelSHA256` from `protokealign digest --model`, and the feature names `input` and `output`. Set `sampleRate`, `windowSamples`, `contextSamples` per edge, `firstBinSample`, `hop`, `normalize`, `labels` in output-column order, and `blankIndex`. The input accepts fixed-length float32 PCM of shape `[samples]` or `[1, samples]`. The output is floating-point class scores of shape `[frames, labels]` or `[1, frames, labels]`. The adapter applies log-softmax. Compute units default to CPU. The repository has no production model bundle. The app takes user-selected files and does not download assets. eSpeak NG is an optional GPL-3.0-or-later external program. [eSpeak NG source and licence](https://github.com/espeak-ng/espeak-ng)

```sh
swift run --package-path macos -c release protokealign infer \
  --audio mix.wav --stem vocals.wav --model phones.mlpackage \
  --manifest manifest.json --cache ./cache --output evidence.json
swift run --package-path macos -c release protokealign align \
  --lyrics sung.txt --evidence evidence.json --espeak "$(command -v espeak-ng)" \
  --output take.phonetics.json
swift run --package-path macos -c release protokealign refine \
  --report take.phonetics.json --audio mix.wav --stem vocals.wav --output refined.phonetics.json
```

`align` can also run inference and reconciliation in one command using the same audio/model arguments as `infer`. Use the same mix, stem and offset for refinement. The CLI writes named outputs exclusively. Optional anchor files map word IDs to `{"sample":16000,"weight":0.6}`, and locks map the same IDs to `{"start":16000,"end":19200}`. All samples use the evidence or report sample rate. The app caches acoustic evidence in `~/Library/Caches/Protoke/PhoneticEvidence`. Removing that folder frees the generated cache; the next review computes the evidence again. The native adapter bounds each run to 30 minutes and rejects oversized posterior matrices and searches with a recoverable error.

## Model screening

| Candidate | Verified output and use | Release considerations |
| --- | --- | --- |
| Meta Wav2Vec2-LV60 eSpeak CTC | Speech-trained cross-lingual phonetic output. The pinned 318 MB int8 ONNX export supplies 392 classes every 20 ms, including blank and control labels. Measured below as a research baseline. | Apache-2.0. ONNX CPU tested, Core ML conversion and parity unverified. [Upstream](https://huggingface.co/facebook/wav2vec2-lv-60-espeak-cv-ft) · [Pinned export](https://huggingface.co/onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX/blob/0c57084ff1713c6ab2edd62ff710176c705f2a27/onnx/model_quantized.onnx) |
| Phoneme-Conditional Singing Analysis | Its pipeline blends MMS forced alignment with IPA-native Wav2Vec2 and flux snapping. The paper’s singing-fine-tuned IPA checkpoint is unpublished. The published benchmark and implementation give a methodological reference. | MIT code with an Apache-2.0 vendored pitch estimator. The research audio is unavailable for redistribution. [Repository and benchmark](https://github.com/gillosae/phoneme-conditional-singing-analysis/blob/main/benchmark/README.md) |
| TIFA | Transcript-conditioned phone alignment with pronunciation scoring. Released coverage lists Mandarin, English, Japanese and Cantonese. Some checkpoints expose aspiration, expiration and glottal stop labels. | MIT code, CC BY-NC-SA 4.0 released model files. A separate native adapter would be needed for its conditioned inputs and roughly one-minute context. [Repository](https://github.com/openvpi/TIFA) · [Weights and coverage](https://github.com/openvpi/TIFA/releases) |
| Allophant Shared | Shared acoustic encoder with log-probabilities for a supplied phone inventory and separate articulatory attribute heads. The model card reports speech results. | Apache-2.0 card. Its compositional inputs and output heads need a conversion and inventory-parity experiment. Singing accuracy is open. [Model card](https://huggingface.co/kgnlp/allophant-shared) |
| Chord AI Base 960h Core ML | 29-class English grapheme CTC with a fixed 60 s input. A native word-alignment comparator. | Apache-2.0 model card. [Inputs and outputs](https://huggingface.co/chordai/wav2vec2-base960h-aligner-coreml) |
| SwiftHeardLyrics Base 960h Core ML | English grapheme CTC with variable-length input. Its reported word-onset numbers are external results. The model card describes why attention uses float32 on CPU. | MIT per its model card. A conversion design reference and English word-level comparator. [Model card and implementation link](https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml) |
| W2v-BERT 2.0 Music Lyrics CTC | 921-class multilingual character output for full mixes with vocal activity and pitch heads. Candidate coarse anchors and voicing evidence. | MIT per the model card. Conversion and benchmark parity are open. [Model card](https://huggingface.co/mrfakename/w2v-bert-2.0-music-lyrics-ctc) |

## Baseline and benchmark results

These are local results on an M1 Mac with 16 GB of RAM. Use `scripts/benchmark_phonetics.py` with the pinned ONNX export, its vocabulary and lawful local copies of each recording plus its original annotation. The script runs only on local files. It can also export one recording's posteriors for the Swift CLI through `--export AUDIO --output EVIDENCE`. The candidate evaluation uses Python and ONNX Runtime. The model adapter and alignment build for macOS do not require them.

The actual legacy baseline was Protoke's automatic cached Parakeet MLX transcriber followed by `lyrics_align.corrected_json`, run on seven separately generated eSpeak words. Reference edges were defined by the first and last samples above −60 dBFS in each clip. Both passes placed 7/7 words.

| Seven-word generated speech | Median onset | Mean onset | P95 onset | Median offset |
| --- | ---: | ---: | ---: | ---: |
| Existing Parakeet MLX + lyric reconciliation | 14.3 ms | 29.9 ms | 92.9 ms | 104.3 ms |
| IPA model + Swift reconciliation, with soft ASR hints | 16.8 ms | 69.0 ms | 277.5 ms | 61.3 ms |

For NUS-48E the expected inputs were the manually annotated CMU phone sequence mapped to IPA, with silence removed from the target sequence and preserved in audio. Consequently these are conditional phone-placement measurements. The experiment does not establish accuracy from written lyrics, G2P accuracy, or a head-to-head singing word baseline. NUS shares the corpus for research use. [NUS Sound & Music Computing Lab](https://smcnus.comp.nus.edu.sg/) · [Duan et al., APSIPA 2013](https://apsipa.com/proceedings/2013/papers/364_NUS-corpus-Duan-2927261.pdf) · [Corpus mirror and research terms](https://huggingface.co/datasets/guey-khala-mari/NUS-48E)

| NUS-48E ADIZ track | Placed / reference | Coarse median onset | Coarse P95 onset | Coarse median offset | Refined median onset / offset |
| --- | ---: | ---: | ---: | ---: | ---: |
| Read 01 | 137 / 146 | 32.5 ms | 112.5 ms | 22.5 ms | — |
| Read 09 | 280 / 314 | 32.5 ms | 92.5 ms | 22.5 ms | — |
| Read 13 | 641 / 676 | 32.5 ms | 92.5 ms | 22.5 ms | — |
| Sing 01 | 137 / 146 | 47.0 ms | 110.9 ms | 63.6 ms | 44.2 / 50.2 ms |
| Sing 13 | 630 / 676 | 36.1 ms | 85.0 ms | 54.8 ms | 33.5 / 50.9 ms |
| Sing 09, source/reference origin mismatch suspected | 287 / 314 | 2943 ms | 3070.5 ms | 2791.4 ms | — |

The Sing 09 audio lasts 140.102 s, and its annotation stops at 137.215 s. The first clear vocal activity is around 6.5 s, and the first annotated phone starts at 3.652 s. The table keeps the unadjusted measurement. The timing origin needs independent confirmation before using that row in an aggregate. For Sing 01 and Sing 13, offset P95 after refinement stayed at about 1293 ms and 496 ms respectively. The local search improved median boundaries in these examples but did not solve long offsets. Quantitative multilingual and overlap results remain open.

Across the six paired takes, 20–140 s of audio took 2.0–13.6 s for ONNX inference. The Swift reconcile stage and report write took roughly 9–60 ms per take. Full Swift command time, including evidence JSON import, was 0.11–0.67 s. The research runner peaked at approximately 1.3–1.6 GB RSS across these runs, including the ONNX session and dataset encoding. This is separate from native Core ML memory and thermal profiling.

The synthetic posterior suite applies early and late shifts of 20, 50, 100, 500, 2000 and 11,000 ms and verifies exact recovery for a known signal, at its 10 ms frame grid. It also checks repeated phones, unsupported phones, an unassigned event, manual locks, Unicode source offsets, report round-tripping, cancellation and retention of original coarse boundaries. `scripts/check_phonetic_coreml.py` runs an artificial classifier through Core ML with a shifted 44.1 kHz stereo stem, then checks window handoffs, sample mapping, content-addressed cache reuse and checksum rejection. Its model is a plumbing fixture.

On the Mac build the same fixture produced a two-word report through **Phonetic Review…** and saved it separately. The existing studio flow also prepared, previewed, saved manual timing and rendered a separate seven-word fixture. eSpeak produced phones for sample words in all five requested languages. That check established G2P availability, with multilingual acoustic validation still open.

### Voice Forge and hand-timed Protoke projects

`scripts/voice_forge_benchmark_fixture.swift` uses Voice Forge's own `renderTimed`
API with the bundled voice and both synthesis noise controls held at zero. It
exports continuous spoken phrases, with pauses between phrases and varying
speech rates, and a reference file based on the Piper graph's word-token
durations. These word ranges follow the synthesis frame clock and have about
11.6 ms frame spacing. They are separate from recogniser output and serve as
synthetic timing references. Actual acoustic edges can differ from the
synthesis schedule.

Run the fixture as an executable with `VoiceForgeCore` and `VoiceForgeTTS`
from a local Voice Forge checkout. It takes two positional paths, the WAV to
create and the JSON reference to create. The bundled patched Piper model must
expose its duration frames. The fixture checks that the frame count times
Piper's 256-sample hop equals the length of the generated audio.

On macOS, if the Voice Forge release products are already built, the fixture
can link directly to the local objects. Point `VF_MACOS` at Voice Forge's
`macos` folder. This uses the current Xcode SwiftPM release layout.

```sh
fixture="$(mktemp -d)"
vf_products="$VF_MACOS/.build/out/Products/Release"
ort_headers="$VF_MACOS/.build/checkouts/onnxruntime-swift-package-manager/objectivec/include"
printf 'module OnnxRuntimeBindings { umbrella "%s" export * }\n' \
  "$ort_headers" > "$fixture/OnnxRuntimeBindings.modulemap"
xcrun swiftc -O -I "$vf_products" -I "$vf_products/include" \
  -Xcc "-fmodule-map-file=$fixture/OnnxRuntimeBindings.modulemap" \
  -F "$vf_products" -L "$vf_products" scripts/voice_forge_benchmark_fixture.swift \
  "$vf_products"/{VoiceForgeCore,VoiceForgeTTS,VoiceCore,OnnxRuntimeBindings}.o \
  -lCEspeakNG -lc++ -framework onnxruntime -Xlinker -rpath -Xlinker "$vf_products" \
  -o "$fixture/vf-fixture"
ln -s "$vf_products/VoiceForge_VoiceForgeTTS.bundle" "$fixture/"
ln -s "$vf_products/VoiceCore_VoiceCore.bundle" "$fixture/"
"$fixture/vf-fixture" "$fixture/speech.wav" "$fixture/speech-reference.json"
```

The project benchmark rebuilds the historical draft from the archived
`.words.json` and supplied lyrics, checks its source hash against the saved
`.sync.json`, and verifies each scored hand edit against the exported
`.corrected.json`. It keeps these timings out of inference and out of the
soft ASR hints. Rows with deliberately untimed words are excluded. It analyses
the original mix and the stem obtained through Protoke's vocal-separation path.
With `--same-audio-asr`, the current local Parakeet path also runs on each
recording, so both methods receive the same input for a given comparison.
Coverage and the statistics for shared words are both reported.

```sh
python scripts/benchmark_protoke_projects.py \
  --projects "$PROJECTS" --model "$IPA_MODEL" --vocab "$IPA_VOCAB" \
  --binary "$PROTOKEALIGN" --espeak "$(command -v espeak-ng)" --same-audio-asr
python scripts/benchmark_protoke_projects.py \
  --speech speech.wav --speech-reference speech-reference.json \
  --model "$IPA_MODEL" --vocab "$IPA_VOCAB" \
  --binary "$PROTOKEALIGN" --espeak "$(command -v espeak-ng)"
```

In the 66-word Voice Forge fixture, the two method comparisons shared 61 words.
The acoustic pass reduced median absolute onset error from 47.1 to 16.6 ms and
median offset error from 64.6 to 41.6 ms on that shared set. The anchored
phonetic pass placed 66 words, while Parakeet placed 61. The optional spectral
pass reduced median offset error over all 66 words from 41.8 to 31.4 ms and
increased the median onset error from 17.3 to 23.6 ms. These are batch
timestamp errors. The runner records inference, alignment, and ASR processing
times as separate measurements.

The eight phrase entrances were also scored against the centre of the first
5 ms RMS window above −50 dBFS in each generated phrase. Parakeet placed five
entrances, and both phonetic passes placed all eight. On the eight entrances,
refinement reduced the median absolute error from 32.7 to 9.9 ms. The refined
P95 was 149.2 ms. This threshold gives an independent waveform-based check on
the first word of each phrase.

Six local songs supplied 824 verified manual word edits. On the 494 stem
words both methods placed, the median onset error fell from 98.4 to 62.5 ms
with phonetic alignment and soft ASR hints. P95 onset error rose from 300 ms
to 4.90 s. Across all 824 stem reference words, the pass recovered 88 onsets
within 100 ms where same-audio Parakeet had left a word unresolved, and 29
placed onsets missed the manual reference by over ten seconds. Full-mix
alignment had a paired median onset error of 180.2 ms versus 100.0 ms for
Parakeet. These results keep phonetic timing application behind manual review.

## Implementation sequence

The [third-pass performance reconstruction](phonetic-performance.md) adds an experimental occurrence timeline and comparative benchmark. It is available through the existing read-only Phonetic Review.

1. **Foundation and research path.** The versioned report, local model contract, native audio preparation, global reconciliation, local spectral experiment and read-only review are in this change. Legacy projects continue to resolve their existing sidecars. No migration synthesises phones for them.
2. **Select an acoustic backend with measured parity.** Benchmark the IPA candidate, an articulatory candidate and a singing-oriented comparator on identical excerpts. Compare Core ML and a native ONNX Runtime option with original CPU posteriors at boundaries, across silence and windows. Keep Original Mix and Vocal Stem runs paired. Confirm licences before bundling any assets. Track install/remove and storage in the product once there is a supported artifact.
3. **Improve global and sustained alignment.** Score alternatives in the pronunciation graph, retain plausible repeated-phrase paths, and estimate separate boundary uncertainty. Evaluate search expansion and use feature-backed duration models during long CTC blanks. Run held-out comparisons before calibrating pruning, confidence or review thresholds. Add handwritten onsets/offsets for English, Hungarian, Polish, Romanian and Dutch, switched-language and non-lexical examples. GTSinger is a supplementary research source with CC BY-NC-SA terms and phone/word TextGrids. [GTSinger dataset terms](https://huggingface.co/datasets/GTSinger/GTSinger/blob/main/dataset_license.md)
4. **Edit and render approved timing.** Extend the current waveform editor with line, word, syllable and phone overlays, a spectrogram and constrained realignment between locks. Add undo and explicit apply/restore operations preserving both original ASR and manual decisions. Then send approved ranges into the common preview/export timing projection and test sustained highlights against audio. Add opt-in, local correction history and robust offset calibration only after held-out testing demonstrates a consistent bias.
