# Native migration roadmap (E29 onwards)

Goal: ordinary users should run Protoke without a Python environment. Research code, benchmarks and tests may stay in Python. This plan comes from the E28 inventory in `PYTHON_INVENTORY.md`.

## Principles

1. **Port the contract, not the module.** Each stage keeps the JSON it already writes: `protoke.scene-plan/2`, the composition recipe, `.words.json`, `.performance.json`, `.visor.json` and the project manifest. A ported stage is accepted only when its output is byte-identical to the Python output on the fixture corpus. A documented numeric tolerance is allowed only where floating-point libraries differ.
2. **Keep Python as the oracle while porting.** Run the Python and native implementations side by side in tests until parity holds. Then remove the runtime call, but keep the Python as a research reference.
3. **Never touch qualified artefacts.** `protokepilot` (`fbf2e3aa…cba`), the music-lyrics model, recognition thresholds and publication policy move only in a dedicated qualification pass.
4. **One acoustic engine.** `ProtokeAcoustics`/`ProtokePhonetics`/`ProtokePerformance` are the engine. New native stages call them and do not duplicate them. Keep their public types free of app concepts, so that Acoustic Core can be extracted later.
5. **FFmpeg stays** as the Compatibility renderer until native rendering is qualified on every platform.

## Stage order

| Stage | Work | Why this order | Size | Exit test |
|---|---|---|---|---|
| **1. Launchers and project I/O** | Call `protokepilot` and `protokealign perform` directly from Swift (they are already native). Read and write `Protoke.project.json` and the track assets natively (`portable_project`, `track_assets`, `render_usage`) | No numerical risk. It removes Python from opening and saving projects | S | Every saved E25–E28 project reopens with identical settings. E24 parity counts unchanged. Helper digest unchanged |
| **2. Lyric presentation and recipe** | Port `lyrics_engine`, `karaoke_timing`, `lyric_sync` and the recipe builder in `render_composition` to `ProtokeComposition`. This makes live look edits fully native | The live preview already consumes the recipe. Porting its producer removes the round-trip for every look edit | M | Recipe JSON identical for the fixture songs × {1, 2 lines} × {word, syllable, sound group, adaptive}. 14,603 unique timestamps |
| **3. Director and automation** | Port `director`, `director_inputs`, `visual_automation`, `music_structure` | Deterministic and seeded, so byte parity is achievable. It needs a NumPy-free FFT and statistics, and `PilotFFT`/`ChannelAnalyser` already exist | M | Plan JSON identical per seed. E27 layout tests. Section labels within tolerance |
| **4. Character performance** | Port `face_*`, `performance_evidence`, `face_audio`, `party_motion`, `audio_visuals` | Large but pure logic. Highest regression risk for the user's presets | M–L | For Posting dials, resting smile and LED layout are pixel-identical. No generic intermediate mouth. Visor track identity |
| **5. Artwork analysis** | Port `artwork.py` to ImageIO/Vision on macOS, and to an image crate in Rust for Windows/Linux | Cached per artwork, so it is rarely on the hot path | M | Protection masks identical on the E27 covers. Protected-pixel audit passes |
| **6. Native audio decode and mux** | Replace FFmpeg decode with AVFoundation, and mux with AVAssetWriter on macOS. Keep FFmpeg on other platforms until E30 | It removes the last FFmpeg need on the Metal path, but does not remove FFmpeg itself | S–M | A/V end difference ≤ 1 ms. Same PCM hash at 16 kHz |
| **7. ASR** | Parakeet TDT on ONNX Runtime in Swift (macOS/Linux) and C# (Windows), with a native mel frontend. Keep MacWhisper import. Offer Python ASR only as an optional add-on until parity | Highest effort. The models already run in ONNX Runtime via `onnx-asr` | L | Word timings equal to `onnx-asr` within 10 ms on the fixture corpus. Same transcript text |
| **8. Stem separation** | ONNX export of a permissively licensed separation model (htdemucs-onnx route). Keep the Python separator as an optional add-on, shared with Stem Forge if possible | Model licences are the blocker more than the code. Separation is optional for karaoke | L | SDR within 0.2 dB of the PyTorch reference on Stem Forge's Suno set |
| **9. Orchestration** | Move the job queue, progress, cancellation and the endpoints the clients call into a native service (Swift on macOS/Linux, C# on Windows), or into a shared Rust core | Last, because it ties everything together | L | All clients pass the end-to-end prepare → edit → export suite without Python on `PATH` |

After stage 6, a user with timed lyrics and existing stems needs no Python to prepare, edit and export. After stage 9, Python is only needed for optional add-ons (separation and ASR, until stages 7–8 reach parity) and for research.

## Model download and validation

- Use `speech-core/ModelStore` (checksummed, resumable) as the single native model store. Record the model, revision, SHA-256 and licence in one manifest, as Stem Forge does in `models.json`.
- Refuse to load a model whose digest differs. Show the licence before the download.
- Keep the qualified pilot model set under a separate, read-only manifest entry.

## Packaging implications

- macOS: the app bundle stops carrying a Python environment after stage 9. ONNX Runtime and espeak-ng data already ship natively. Notarisation needs hardened-runtime entitlements for ONNX Runtime JIT, if used.
- Windows: `Protoke.Engine` (C#) becomes the native service. ONNX Runtime DirectML or CPU. FFmpeg is optional.
- Linux: Swift GTK client plus the Rust wgpu renderer. ONNX Runtime CPU. FFmpeg from the distribution.
- Stem separation and Whisper fallbacks stay optional downloads because of their size and licences.
