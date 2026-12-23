# Third-party notices and runtime requirements

Protoke source and the shared Workshop helpers included in this archive are MIT-licensed. See `LICENSE` and the upstream repositories for [site-core](https://github.com/snepssen/site-core) and [tools-core](https://github.com/snepssen/tools-core).

| Component | Role and packaging policy |
| --- | --- |
| FFmpeg, FFprobe, libass and libx264 | The host supplies these programs and libraries, unless a Mac app was built with `PROTOKE_MEDIA_TOOLS`. Such an app carries them with their licence texts in `Contents/Resources/Licenses/Media`, and its FFmpeg is covered by the GPL. The build configuration determines the FFmpeg licence and obligations. Common full builds enable GPL components. [FFmpeg legal information](https://ffmpeg.org/legal.html) · [libass](https://github.com/libass/libass/blob/master/COPYING) |
| libass on Windows | The Windows ZIP carries libass (ISC) and the libraries it needs, built by [MSYS2](https://packages.msys2.org/packages/mingw-w64-ucrt-x86_64-libass), as separate files. Some of them are under the LGPL. `Licenses/libass` lists every part with its version and licence texts. |
| Swift, Foundation and Apple platform frameworks | The Mac app uses the host Swift and Apple frameworks. The Linux app statically links the Swift runtime and includes its licence. [Swift licence](https://www.swift.org/LICENSE.txt) |
| GTK 4, GStreamer and libcurl | The Linux host supplies these libraries and its playback plugins. [curl licence](https://curl.se/docs/copyright.html) [GTK](https://gitlab.gnome.org/GNOME/gtk/-/blob/main/COPYING) · [GStreamer](https://gstreamer.freedesktop.org/documentation/frequently-asked-questions/licensing.html) |
| Microsoft .NET and Windows Desktop Runtime | The Windows ZIP carries the .NET 10 Desktop Runtime (MIT) and the Swift runtime libraries (Apache 2.0 with runtime exception). Microsoft's notices are in `Licenses/dotnet`. [Runtime notices](https://github.com/dotnet/runtime/blob/main/THIRD-PARTY-NOTICES.TXT) |
| ONNX Runtime | Speech recognition, music-aware word timing and optional Apple native IPA inference. MIT. A build made with `PROTOKE_ONNX_LIBRARY` bundles the library and its licence; other builds leave it out. The C headers in `macos/Sources/COnnxRuntime` are unchanged copies. [ONNX Runtime licence](https://github.com/microsoft/onnxruntime/blob/main/LICENSE) |
| MLX | Speech recognition on Apple silicon. A build made with `PROTOKE_MLX_SWIFT` bundles [MLX Swift](https://github.com/ml-explore/mlx-swift), [MLX](https://github.com/ml-explore/mlx) with its compiled shaders, MLX C, {fmt} and JSON for Modern C++ (all MIT), and metal-cpp and [Swift Numerics](https://github.com/apple/swift-numerics) (Apache 2.0). Other builds leave them out. The recogniser is ported from [parakeet-mlx](https://github.com/senstella/parakeet-mlx) 0.8.1 (Apache 2.0). All licences are in the app's `Resources/Licenses`. |
| Core ML | A macOS system framework. Compatible user-supplied models have their own terms. Apple's BSD-3-Clause coremltools is used only to generate the optional test model. [coremltools](https://github.com/apple/coremltools/blob/main/LICENSE.txt) |
| eSpeak NG | Optional external phonemizer. Its GPL terms apply to its distribution. [eSpeak NG licence](https://github.com/espeak-ng/espeak-ng/blob/master/COPYING) |
| Parakeet TDT | Optional ASR model. Protoke's pinned v2/v3 models and converted weights have their own upstream notices. [NVIDIA Parakeet v2 model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) · [Portable v2 ONNX export](https://huggingface.co/istupakov/parakeet-tdt-0.6b-v2-onnx) · [MLX export](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2). All three are licensed under CC BY 4.0. |
| IPA INT8 and TIFA | Model weights are external. The pinned IPA checkpoint lists Apache 2.0. The optional TIFA research weights use CC BY-NC-SA 4.0. [Pinned IPA model card](https://huggingface.co/onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX/tree/0c57084ff1713c6ab2edd62ff710176c705f2a27) · [TIFA release](https://github.com/openvpi/TIFA/releases/tag/v1.0.0) |
| Optional models | Downloaded by the user, never part of an archive. Each keeps its own terms: see the repository's `research/e35/LICENCES.md`. |
| Type and art | The packaged app uses the project icon and host fonts. Website fonts, screenshots and demos stay with the website. Fraunces, Libre Franklin and JetBrains Mono are SIL OFL 1.1 and ship with their original notices in [docs/fonts](https://github.com/snepssen/protoke/tree/main/docs/fonts). User artwork and music stay in the user's project. |

The machine-readable release inventory lists bundled software. Tool versions describe the build environment. Optional dependencies are installed separately.


## Portable compositor

Windows and Linux archives include a Rust executable built from the pinned
`PORTABLE-CARGO.lock`. The wgpu stack uses MIT or Apache 2.0 licensing. The
package SBOM lists every crate inside the program with its licence, and
`Licenses/rust` holds the licence texts. The GPU driver is a system
dependency, and on Linux so is libass.
