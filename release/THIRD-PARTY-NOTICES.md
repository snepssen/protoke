# Third-party notices and runtime requirements

Protoke source and the shared Workshop helpers included in this archive are MIT-licensed. See `LICENSE` and the upstream repositories for [site-core](https://github.com/snepssen/site-core) and [tools-core](https://github.com/snepssen/tools-core).

| Component | Role and packaging policy |
| --- | --- |
| Python | The render service requires an external Python 3.10 or later installation. [Python licence](https://docs.python.org/3/license.html) |
| FFmpeg, FFprobe, libass and libx264 | The host supplies these programs and libraries. The build configuration determines the FFmpeg licence and obligations. Common full builds enable GPL components. [FFmpeg legal information](https://ffmpeg.org/legal.html) · [libass](https://github.com/libass/libass/blob/master/COPYING) |
| Swift, Foundation and Apple platform frameworks | The Mac app uses the host Swift and Apple frameworks. The Linux app statically links the Swift runtime and includes its licence. [Swift licence](https://www.swift.org/LICENSE.txt) |
| GTK 4, GStreamer and libcurl | The Linux host supplies these libraries and its playback plugins. [curl licence](https://curl.se/docs/copyright.html) [GTK](https://gitlab.gnome.org/GNOME/gtk/-/blob/main/COPYING) · [GStreamer](https://gstreamer.freedesktop.org/documentation/frequently-asked-questions/licensing.html) |
| Microsoft .NET and Windows Desktop Runtime | The Windows ZIP is framework-dependent. Install the matching .NET 10 Desktop Runtime. [Runtime notices](https://github.com/dotnet/runtime/blob/main/THIRD-PARTY-NOTICES.TXT) |
| ONNX Runtime | Optional Python ASR and optional Apple native IPA inference. The standard release build leaves the optional Swift ONNX library outside the archive. [ONNX Runtime licence](https://github.com/microsoft/onnxruntime/blob/main/LICENSE) |
| Core ML | A macOS system framework. Compatible user-supplied models have their own terms. Apple's BSD-3-Clause coremltools is used only to generate the optional test model. [coremltools](https://github.com/apple/coremltools/blob/main/LICENSE.txt) |
| eSpeak NG | Optional external phonemizer. Its GPL terms apply to its distribution. [eSpeak NG licence](https://github.com/espeak-ng/espeak-ng/blob/master/COPYING) |
| Parakeet TDT | Optional ASR model. Protoke's pinned v2/v3 models and converted weights have their own upstream notices. [NVIDIA Parakeet v2 model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) · [Portable v2 ONNX export](https://huggingface.co/istupakov/parakeet-tdt-0.6b-v2-onnx) · [MLX export](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2) |
| IPA INT8 and TIFA | Model weights are external. The pinned IPA checkpoint lists Apache 2.0. The optional TIFA research weights use CC BY-NC-SA 4.0. [Pinned IPA model card](https://huggingface.co/onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX/tree/0c57084ff1713c6ab2edd62ff710176c705f2a27) · [TIFA release](https://github.com/openvpi/TIFA/releases/tag/v1.0.0) |
| Optional Whisper and separation engines | Any optional models selected through the host installation retain the terms of their specific checkpoint. [faster-whisper](https://github.com/SYSTRAN/faster-whisper) · [audio-separator](https://github.com/nomadkaraoke/python-audio-separator) |
| Type and art | The packaged app uses the project icon and host fonts. Website fonts, screenshots and demos stay with the website. Fraunces, Libre Franklin and JetBrains Mono are SIL OFL 1.1 and ship with their original notices in [docs/fonts](https://github.com/snepssen/protoke/tree/main/docs/fonts). User artwork and music stay in the user's project. |

The machine-readable release inventory lists bundled software. Tool versions describe the build environment. Optional dependencies are installed separately.


## Portable compositor

Windows and Linux archives include a Rust executable built from the pinned
`PORTABLE-CARGO.lock`. The wgpu stack uses MIT or Apache 2.0 licensing. The
lock records transitive package versions and the package SBOM lists the
corresponding components. The GPU driver and libass are system dependencies.
See each upstream crate distribution for its licence text.
