# Start Protoke

Extract the entire archive. Protoke needs FFmpeg with libass, libx264 and FFprobe. Put them on PATH, unless your Mac app already carries them. No package uses Python. An existing timed transcript lets you render offline without installing a transcription engine.

On macOS, Settings reports whether the bundled analyser supports native ONNX inference. Packages built
with `PROTOKE_ONNX_LIBRARY` include that runtime for speech recognition, music-aware word timing and phoneme inference. Other builds use the available speech recogniser or
an existing transcript. Installing model files alone cannot enable inference in a build without ONNX.

- On macOS, open `Protoke.app`. Check the signing status in `BUILD.json`.
- On Windows x64, run `Run-Protoke.cmd`.
- On Ubuntu 24.04 x64 or a compatible system, install libcurl, GTK 4 and GStreamer including its base and good playback plugins. Run `./Run-Protoke.sh`. The archive contains the Swift runtime.

Install optional models only when you need them. Source builds and troubleshooting are covered in the repository's [build and release guide](https://github.com/snepssen/protoke/blob/main/docs/build-and-release.md).


## Windows and Linux GPU rendering

The archive launches with its bundled compositor. Install libass and a
supported Vulkan or Direct3D 12 driver to use it. On Windows, set
`PROTOKE_LIBASS` to an absolute path to the compatible libass DLL if the
renderer cannot find it. Libraries accompanying that DLL belong in the same
directory. Linux uses system libass and the Vulkan loader.

Open **Look → Music** to choose a renderer and music preset. The Sync preview
plays a short rendered proof. Changing a prepared modulation route updates
the next proof and export. Use **Save with Song** to retain the edit. The
prepared recipe uses the same timing and effect values on each operating
system. FFmpeg stays available for compatibility export and portable encoding.

From the package's `App` directory, run `protoke-render --list-devices` or
`protoke-render.exe --list-devices` to see adapters. A software GPU adapter
requires an explicit `PROTOKE_GPU_SOFTWARE=1` for correctness testing.

## Troubleshooting and moving projects

Use **Diagnostics** to inspect graphics, encoder trials and the most recent local failure. The built-in checks use generated media. Save and review the ZIP before attaching it to a support report. Use **Save Portable Project** from a prepared song and **Add Folder** to reopen a portable project. See the repository's [support guide](../docs/support.md), [portable project guide](../docs/project-portability.md) and [hardware qualification procedure](../docs/hardware-qualification.md).
