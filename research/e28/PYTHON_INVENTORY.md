# E28 Python and native dependency inventory

This is the state of `claude/protoke-e28`. The working tree was audited from imports and call sites, not from documentation. Tests were not re-read for this table. The line counts are from `wc -l` at the time of the audit.

## How Python runs today

The signed macOS app is a SwiftUI client. On launch, `NativeService.swift` starts `app.py` as a loopback HTTP service. It uses `<dev root>/.venv`, the bundled backend `.venv`, or `~/Library/Application Support/protoke/python/bin/python`. A per-launch random token guards every request (`X-Protoke-Token`). **Python therefore runs during every ordinary session**, including sessions that only open a project, edit the look and export. The Linux GTK client and the Windows WPF client use the same service contract.

The service and the native helpers split the work like this:

| Native (no Python needed for the work itself) | Python (runs in the service) |
|---|---|
| Metal compositor and VideoToolbox encode (`ProtokeMetal`, `protokerender`) | Orchestration, job queue, progress, cancellation (`app.py`) |
| Preview drawing (`ProtokeMac` → `MetalCompositor`) | Composition recipe and director plan (`render_composition`, `director`, `director_inputs`) |
| Qualified acoustic pilot (`protokepilot`, SHA-256 `fbf2e3aa…cba`) | Lyric styling, presentation units, ASS (`lyrics_engine`, `karaoke_timing`, `lyric_sync`) |
| Music-lyrics CTC model, eSpeak phonemes, alignment (`protokealign`, `ProtokeAcoustics`, `ProtokePhonetics`, `ProtokePerformance`) | Face track and performance (`face_*`, `performance_evidence`, `performance_timing`, `audio_visuals`, `party_motion`) |
| ASS rasterisation in the export (`ProtokeASS` + libass) | ASR adapters, stem separation adapters, model install (`transcribe/`, `separate/`, `components`, `bootstrap`, `workshop/`) |
| Portable wgpu renderer (`portable/`, Rust) | Artwork analysis, music structure, stem evidence, automation (`artwork`, `music_structure`, `stem_evidence`, `visual_automation`) |
| | Project files, settings, usage log, diagnostics (`portable_project`, `track_assets`, `render_usage`, `diagnostics`) |

## Inventory

**Runs in normal use** means that the code executes in an ordinary prepare, edit or export session. **Complexity** is the estimated porting effort. S is under a week, M is one to three weeks and L is longer or depends on research parity. **Platforms** lists where the function is needed. "All" means macOS, Windows and Linux.

| Responsibility | Module(s) | Why Python today | Native already in the user's projects | Runs in normal use | Can stay dev-only? | External runtime / models | Licensing / redistribution | Complexity | Regression tests needed |
|---|---|---|---|---|---|---|---|---|---|
| Application orchestration, HTTP API, job queue, cancellation | `app.py` (3,255 lines) | Historical: began as a browser app | SwiftUI client state (`StudioModel`), WPF/GTK clients | Yes | No | None (stdlib) | MIT, own code | L, best done last, piece by piece | Endpoint contract tests, `tests/test_app*.py`, end-to-end prepare/export |
| ASR | `transcribe/` (`onnx_parakeet`, `mlx_parakeet`, `whisper_engine`, `macwhisper`, `hub`) | Model packages are Python (`onnx-asr`, `parakeet-mlx`, `faster-whisper`) | ONNX Runtime is already linked by `ProtokeAcoustics`. `speech-core` has `ModelStore` and `SileroVAD` but no recogniser. No native Parakeet decoder exists yet | Yes, when a song has no timed words | No | Parakeet TDT 0.6B v2/v3 (ONNX or MLX), Whisper (CTranslate2). Downloads from Hugging Face | Parakeet CC-BY-4.0 (attribution). Whisper MIT. `onnx-asr` MIT. `parakeet-mlx` Apache-2.0 | L: Parakeet TDT decoding in Swift/C# over ONNX Runtime, plus a mel frontend | Word-time parity on the E23 fixture corpus and NUS references, against `tests/test_transcribe*` |
| Stem separation | `separate/` (`uvr` → `audio-separator`, `demucs_engine`) | PyTorch models | None native. Stem Forge also uses a Python worker (`stem-forge/worker`). An `htdemucs-onnx` export is listed in Stem Forge `MODELS.md` | Only when separation is on and no stems were found | No for users who want separation. Optional feature | PyTorch (~1 GB), UVR/MDX/Demucs weights | Several weights lack a plain permissive licence (see Stem Forge `MODELS.md` ⚠ flags) | L: ONNX export, chunking/overlap-add, numerical parity | SDR against the Suno stem references already used by Stem Forge. Vocal-stem identity in `stem_evidence` caches |
| Model discovery, install, environment | `components.py`, `bootstrap.py`, `workshop/`, `ipa_model.py`, `platform_support.py` | `pip` installs | `speech-core/ModelStore` (checksummed model store) | Yes (status checks at launch) | Mostly. Becomes a native model store | Hugging Face downloads | Pinned checksums needed | M | Install/uninstall in a clean profile. Checksum refusal |
| Acoustic processing (qualified pilot) | `acoustic_pilot.py` → `protokepilot` | Python only launches the native helper and reads its JSON | `protokepilot` (native, qualified) | Only when the experimental pilot is enabled | Launcher only | ONNX phoneme model, eSpeak | Model licences recorded in E24 | S (move the launcher) | E24 parity set: 1,616 words / 1,429 roles / 1,424 variants. **Helper digest must stay `fbf2e3aa…`** |
| Music-lyrics alignment | `acoustic_performance.py` → `protokealign perform` | Python launches the helper and caches | `protokealign`, `MusicLyricsModel` | Yes when the model is installed | Launcher only | `aligner-int8.onnx` (MIT, weights from w2v-bert music-lyrics CTC) | MIT | S | Cached posterior identity, word assignments |
| Pronunciation handling | `ipa_model.py`, `performance_timing.py`, `face_visemes.py` | Model fetch plus pure logic | `ESpeakPhonemizer` (`ProtokeAcoustics`), `voice-core/EspeakPhonemizer` | Yes | No | espeak-ng data | espeak-ng GPL-3.0. It is already handled in `voice-core` as a separate binary/data package | M | Viseme sequence identity for the fixture songs |
| Alignment and lyric reconciliation | `lyrics_align.py`, `lyric_sync.py`, `karaoke_timing.py` | Pure Python (difflib, unicodedata) | `ProtokePerformance/SequenceMatcher.swift`, `ProtokePhonetics/Alignment.swift` | Yes | No | None | Own code | M: deterministic, but difflib parity matters | Word-for-word identity on every `tests/fixtures` song. Manual locks preserved |
| Artwork analysis | `artwork.py` | NumPy plus FFmpeg decode. Optional native vision CLI | Vision/CoreImage on macOS. No cross-platform equivalent yet | Yes, once per artwork (cached) | No | FFmpeg/ffprobe | Own code | M | Protection masks and text polygons identical on the E27 covers. 285,465 protected-pixel audit |
| Musical structure analysis | `music_structure.py`, `director_inputs.py`, `stem_evidence.py` | NumPy features | `ChannelAnalyser`/`PilotFFT` (Swift) cover similar primitives | Yes, once per song (cached) | No | None | Own code | M: needs numerical parity | Section boundaries and labels on the E26/E27 benchmarks within tolerance |
| Director plan generation | `director.py` (991), `render_composition.py`, `visual_automation.py` | Pure Python plus NumPy | `ProtokeComposition` decodes the plan. It does not generate one | Yes, on every regenerate | No | None | Own code | M: deterministic, seeded. Port with byte-identical plans | Plan JSON identity per seed (`tests/test_director*.py`). E27 layout tests |
| Character performance compilation | `face_performance.py`, `face_expression.py`, `face_render.py`, `face_visor.py`, `face_shapes.py`, `face_matrix.py`, `performance_evidence.py`, `face_audio.py`, `party_motion.py`, `audio_visuals.py` | Pure Python. The FFmpeg envelope decode | `ProtokeMetal/CurvedVisor.swift` draws the result | Yes | No | FFmpeg for envelopes | Own code | M–L | For Posting resting smile, no generic intermediate mouth, `tests/test_face*`, visor track identity |
| Project serialisation | `portable_project.py`, `track_assets.py`, `render_usage.py` | Pure Python | `StudioState.swift` reads parts of it | Yes | No | None | Own code | S | Existing projects reopen byte-for-byte. Migration tests |
| Rendering preparation (recipe, ASS) | `render_composition.py`, `lyrics_engine.py`, `video_effects.py`, `video_formats.py` | Pure Python | `ProtokeComposition`, `ProtokeASS` consume the recipe | Yes | No | None | Own code | M | Recipe identity. 14,603 unique timestamps. A/V end difference |
| FFmpeg Compatibility rendering | `app.py` `run_encoder`, `render_composition.probe_encoder` | Drives FFmpeg | Native path replaces it on Metal | Only with the Compatibility renderer or Extreme Strobe | No. Intentional fallback | FFmpeg with libass | LGPL/GPL depending on build. Not bundled today | Keep (see FFmpeg section) | Compatibility export smoke test |
| Diagnostics and support bundle | `diagnostics.py`, `diagnostic_fixture.py` | Pure Python | — | On demand | No | None | Own code | S | Bundle contents redaction tests |
| Build tooling | `scripts/check_release.py`, `scripts/*` | Convenience | Shell/Swift scripts | No | Yes | — | — | — | — |
| Tests | `tests/` (314 + 3 tests) | Test the Python service | Swift tests (31) | No | Yes | — | — | — | — |
| Research tools | `research/e*/`, `scripts/e*`, `scripts/benchmark_*` | Research | — | No | Yes, and should stay | — | — | — | — |

## FFmpeg responsibilities (kept on purpose)

FFmpeg is not a Python dependency and is not removed in E28.

| Use | Where | Native alternative available? |
|---|---|---|
| Audio decode to PCM for ASR, envelopes, tempo and waveform | `transcribe/audio.py`, `face_audio.py`, `video_effects.py`, `audio_visuals.py` | AVFoundation on macOS. Media Foundation/GStreamer elsewhere. Not yet ported |
| Image probe and decode for artwork analysis | `artwork.py` | ImageIO/CoreImage on macOS |
| Muxing source audio with the native video | `app.py` native path. The research `native_video` helper | AVAssetWriter can mux on macOS. Not yet used for audio |
| Compatibility renderer (libass burn-in, filters, Extreme Strobe, frame warps) | `app.py` | No. This is the intended compatibility path |
| Proof clip in the workspace (`api/studio/clip`) | `StudioModel.renderProofClip` | Live Metal preview replaces it in ordinary use |
| Encoder probe | `render_composition.probe_encoder` | VideoToolbox query on macOS |

## Python packages actually imported in production

The core is standard library plus **NumPy**. Optional packages are each imported lazily by an adapter: `onnx_asr`, `parakeet_mlx`, `faster_whisper`, `huggingface_hub`, `audio_separator` (PyTorch), `demucs` and `webview`. `tkinter` appears only as a legacy file-dialog fallback in `platform_support`.
