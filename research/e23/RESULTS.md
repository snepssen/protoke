# E23 measured results

All coordinates remain on the master-sample clock. Archive results and native diagnostics are distinct. See the run’s benchmark.json for per-item scores, source provenance and exact retained paths.

## Parity

| Measurement across 11 vectors | Largest observed deviation or count |
|---|---:|
| Source folding and PCM decode | 2.74e-8 absolute |
| YIN resampled input | 2.91e-8 absolute |
| Power bins in tested windows | 1.28e-8 maximum, zero beyond the prescribed absolute and relative tolerance |
| Pitch in common voiced frames | 0.000077 Hz, all voicing masks equal |
| E9 derived dB/shape | 2.884 dB maximum, worst per-case P99.9 0.801 dB |
| Flatness | 0.01694 dB |
| Flux | 0.03172 maximum |
| E10 context | 0.01913 maximum |
| E9 and E10 outputs | 0.00524 and 0.00421 maximum |
| E9 endpoint positions | 93 exact, zero removed and zero added |
| Chunk feature comparison | zero difference at 64 frames and 16,384 frames |
| Chunk E10 output | 1.4e-7 maximum, all endpoint positions exact |

The test vectors include silence, very quiet samples, first and last sample impulses, stereo, sustained pitch, pitch glide, a very short extract, real fireworks, dense singing, a sustained performance and processed vocal chops. The four named tolerance failures remain visible in parity.json. The cross-rate AVAudioConverter comparison used a 44.1 kHz stem on a 48 kHz clock, reproduced 79,200 expected samples, found zero integer lag and measured about 0.00020 maximum central PCM deviation from SciPy’s Kaiser filter. That cross-rate comparison characterises two converters.

| Existing known-word NUS method | Edges within 20/30/50 ms | 30 ms recall | Complete groups at 30 ms |
|---|---:|---:|---:|
| E20 conservative | 10/13/13 of 13 | 29.5% | 0 |
| E21 conservative | 10/12/12 of 12 | 27.3% | 0 |
| E21 broad | 20/23/24 of 26 | 52.3% | 18 |
| E22 strict additive | 12/15/15 of 15 | 34.1% | 0 |
| E23 cached compatibility | The identical E22 strict decisions | 34.1% inherited | 0 inherited |
| E23 fresh internal alignment | Unmeasured | — | — |

E22 strict preserved all 13 correct E20 edges. Its median onset and release errors were 14.6 and 12.7 ms. The E22 replay matched the deterministic prior outputs. That reference uses known word identity. No blind dataset was found in the enumerated local NUS archives. The 93 exact early-stage role decisions are a portability result.

## Full-length sources

Cold/warm are native helper seconds. RSS is cold process high-water MiB. The E22 columns report only the associated excerpt and clock, where a compatible archive exists. Unknown sound observations remain independently addressable.

| Source | Full duration | Native onset/release proposals | Cold / warm | RSS | E22 excerpt words / mixed / sound / syllable |
|---|---:|---:|---:|---:|---:|
| Maybe One More | 243.4 s | 514 / 572 | 10.04 / 0.16 s | 328 | 142 / 56 / 56 / 9 |
| O Come, Save Me | 303.6 s | 1,003 / 1,037 | 12.71 / 0.18 s | 371 | 163 / 73 / 72 / 3 |
| Verdict Garbage | 378.0 s | 716 / 853 | 15.86 / 0.41 s | 453 | 191 / 73 / 73 / 5 |
| Single File | 298.4 s | 784 / 884 | 12.49 / 0.17 s | 365 | 264 / 96 / 95 / 6 |
| The Courtesy Forecast | 332.8 s | 1,355 / 1,498 | 13.81 / 0.20 s | 395 | 190 / 95 / 92 / 4 |
| Poor Decision | 272.0 s | 758 / 854 | 11.21 / 0.14 s | 315 | No matching E22 window |
| Karubi Birthday cached vocal | 205.9 s | 163 / 209 | 6.54 / 0.09 s | 189 | No matching E22 window |
| Calm Before the Boom | 273.8 s | 660 / 702 | 11.44 / 0.18 s | 368 | 290 fresh ASR words, no matching E22 window |

For *Maybe One More*, the supplied lead gave 1,086 proposals and the mix gave 3,000. For *O Come, Save Me*, the backing lane gave 637 independently of the 2,040 lead proposals. In the seven-second rendered fixture the mix, supplied and automatically separated sources yielded 114, 148 and 119 respectively with equal output duration. The differences are sensitivity to source, without reference-level correctness comparisons. The extracted *Poor Decision* source and the *Karubi Birthday* voice reused existing local separation outputs. The birthday cache has its own source clock. The full-song report retains the scoped unknown sections and all preliminary event counts.

The longest initial native run spent 14.77 seconds in features, 0.30 in model inference, 0.10 decoding and below 0.01 emitting events. A separate profiled native run used 6.4 MiB at startup and 408.2 MiB peak, an incremental process high-water of 401.8 MiB. The private evidence cache occupied about 47 MiB after the library and fixture runs. Audio collections and compatible model tensors are referenced locally. Current computation chunks model activations, reuses FFT scratch and keeps compact song-wide feature rows for global normalisation. The helper has a 15-minute duration ceiling.

## Application and rendering

The fixture retained all 16 recognised word clocks across disabled and enabled modes. It found 148 native proposals and 10 locally mapped words in Sound or Adaptive, one in Syllable, and zero internal highlights in Word mode. Reopening restored the same clock, exact display cue metadata and a native cache hit. The manual timing fixture verifies source attachment, a changed endpoint, a deliberate lock and an untimed word. It measures preservation and abstention, with no human editing-time measurement.

| Render proof | 30 fps | 60 fps |
|---|---:|---:|
| Decoded frames / expected | 210 / 210 | 420 / 420 |
| First rendered transition for 2.070 s cut | 2.100 s | 2.083 s |
| Frame quantisation lag | 30.0 ms | 13.3 ms |
| Mean pixel error to matching preview around selected edge | 0.86 / 255 | 0.86 / 255 |
| Text coverage upload volume, whole clip | 2,420,528 bytes | 2,420,528 bytes |
| Peak frame upload | 55,951 bytes | 55,951 bytes |
| Measured native encoding wall time, video stage | 0.62 s | 0.74 s |
| Decoded audio minus video duration | 0 ms | 0 ms |

The decoded cue was identified against both adjacent native preview rasters on the 394 changed pixels. M1 Metal and hardware H.264 were exercised. Compositor and encoder timing exclude ASR and UVR. Transport and sample-rate conversions were otherwise unchanged. The full Studio export additionally tested the existing mux and publication path on the fixture.

## Regression gates

The Mac Swift suite and the Linux arm64 Swift suite each passed 31 tests. On Linux, breaking two inference-heavy expressions into typed steps addressed a Swift 6.2 compile-time limitation while preserving the original decisions and test assertions. Python passed 294 tests with one skip, including projection cache, exact timing, ambiguity and lock cases. The cached arm64 Linux Rust renderer unit passed against an unchanged Rust tree. A fresh offline Cargo build lacked a cached crates.io dependency. Windows runtime and physical GPU tests remain unverified.

The For Posting preset file still matches the archived preset checksum. The publication audit reports the same 19 inherited private-path findings in earlier research files and zero new findings. Those paths belong to local artefacts in earlier isolated passes. The E23 build is for local use.
