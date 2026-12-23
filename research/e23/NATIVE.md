# E23 native architecture and parity

The Mac pilot uses a dedicated Swift component inside ProtokeAcoustics and the bundled protokepilot executable. This keeps the feature and inference path independent of SwiftUI, ASS rendering and the Python Studio service. The existing stable IPA and musical ONNX paths remain available according to their current installation contracts. E23 does not repurpose those models as the E9 detector.

| Component | Reuse and compatibility |
|---|---|
| PCM, channel folding and rate conversion | Existing Protoke AnalysisAudio, AVAudioFile and AVAudioConverter. The full source clock is authoritative. A vocal source must match the expected extent and is tracked separately. Cross-source converter kernels differ from SciPy’s Kaiser filter. |
| FFT and spectral scaling | Existing Accelerate family, with a Bluestein plan for the non-radix-two E9 geometries. E9 periodic Hann, zero-centred padding, exact FFT bin frequency, one-sided power scale and mel/band layout are explicit. Existing Protoke Spectrogram uses different power and window conventions for its own tasks. |
| Pitch and periodicity | The Stem Forge 16 kHz Kaiser polyphase convention and YIN 800-sample reference, lag, cumulative difference and interpolation. The Swift implementation uses Accelerate autocorrelation and publishes pitch quality/voicing separately. |
| E9/E10 model runner | Private checked-in architecture, with frozen tensors exported offline from existing checkpoints. CPU inference uses Accelerate matrix multiplication for the same dilated convolution, clipping, SiLU and sigmoid. No model is downloaded or trained here. The app can omit these weights. |
| Shared analyses | Stem Forge keeps its loudness and harmonic worker. Media Preflight keeps its FFmpeg-based loudness, transients, peaks and silence contract. The two can consume E23 clocks and trajectories without changing their own measurement definitions. |
| Existing native ONNX | Protoke’s AcousticWindowRunner and MusicLyricsModel remain separate documented backends. The signed E23 pilot was built without the optional ONNX Swift package. The research comparison activates the Swift E9/E10 tensors. |
| Text rendering | Existing layout, composition and libass coverage atlas shared by Metal preview and native export, with compatibility renderer available. The stage feeds grapheme-safe ranges and existing timed colour runs, rather than a new per-frame glyph raster pipeline. |

## Numeric and memory layout

PCM is mono Float32 at an integer rate. Windows are 5.5, 22 and 44 ms on a 2.5 ms master grid with integer rounding inherited from E9. Every centred analysis window reads the original PCM, including at a chunk edge. Pad only at true source boundaries. The full feature matrix packs 30 Float32 features per window followed by voicing, pitch and pitch-delta descriptors. Temporary spectral bins are recycled. E10 consumes frame-major Float32 rows of width 66, with the original relative harmonic envelope, filtered voicing, pitch deltas and correlations.

Network layers pad only at source edges. Chunked computation overlaps by the network receptive context and publishes each retained frame once. Song-wide percentiles, f0 interpolation and continuous context are calculated on the complete source. Current memory is bounded by the 15-minute source cap and compact feature tables. A future decoder stream can turn the features and sample buffer into rolling state while retaining documented global or staged normalisation. The measured implementation is not constant-memory streaming.

Parity limits were fixed in the protocol before running vectors. Files in the private run provide the complete decision comparison. Numerical differences outside the declared dB/shape bounds and AVAudioConverter kernel differences are visible. A downstream port must recheck the selected model and thresholds at each precision change.

## Licensing and platform boundary

The research weights remain outside the application bundle and Git. The helper has no Python runtime dependency, uses the host’s Accelerate/CoreAudio components, and calls only private local data. Earlier research tensor terms still apply to this use. The project and public interchange are MIT-compatible. Windows and Linux remain on their existing compatible processing paths. Shared Swift and Rust tests do not establish native acoustic runtime parity on those platforms.
