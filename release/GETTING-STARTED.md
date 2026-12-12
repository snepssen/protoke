# Start Protoke

Extract the entire archive. The shared render service needs Python 3.10 or later and FFmpeg with libass, libx264 and FFprobe. Put the media tools on PATH. An existing timed transcript lets you render offline without installing a transcription engine.

- On macOS, open `Protoke.app`. Check the signing status in `BUILD.json`.
- On Windows x64, install the .NET 10 Desktop Runtime, then run `Run-Protoke.cmd`.
- On Ubuntu 24.04 x64 or a compatible system, install libcurl, GTK 4 and GStreamer including its base and good playback plugins. Run `./Run-Protoke.sh`. The archive contains the Swift runtime.

Set `PROTOKE_PYTHON` to an interpreter path when the default is unsuitable. Install optional models only when you need them. Source builds and troubleshooting are covered in the repository's [build and release guide](https://github.com/snepssen/protoke/blob/main/docs/build-and-release.md).
