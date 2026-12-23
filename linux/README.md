# Protoke on Linux

The Linux studio is the same Swift core as the macOS app, in a GTK window.
It prepares, edits, previews and exports songs without Python.

Install a Swift 6 toolchain and FFmpeg with libass support. On Debian and
Ubuntu, install `pkg-config`, `libgtk-4-dev` (GTK 4.4 or later),
`libgstreamer1.0-dev`, `gstreamer1.0-plugins-base` and
`gstreamer1.0-plugins-good`. The live preview needs a Vulkan driver, and Rust
to build its renderer.

Recognition runs on ONNX Runtime. Download the pinned build once and name it
when you start from the checkout. Release packages contain it.

```sh
export PROTOKE_ONNX_LIBRARY="$(python3 scripts/fetch_runtime.py linux-x64 onnxruntime | tail -1)"
./linux/start.sh
```

Pass audio files, folders or saved projects to open them on launch. The models
are downloaded from **Settings › Render Settings**. Sounds inside words also
need `espeak-ng` from your distribution.

## Workspaces

The preview and its transport stay in place while the workspace changes.

- **Media:** the queue, artwork, lyrics and stems of each song, shared files,
  and what preparation analyses. Drop files on the window to add them.
- **Sync:** the performed timeline. Drag a word or its edges, or type its times.
  Uncertain words, repetitions and the analysis stages are listed at the side.
- **Studio:** Look, Direction, Character and Effects. Changes show in the
  preview and never repeat the analysis.
- **Export:** renderer, destination, existing files and results. Export again
  after a failure, or save everything as a portable project.

| Keys | Action |
| --- | --- |
| Space | Play or pause |
| Ctrl+1 to Ctrl+4 | Media, Sync, Studio, Export |
| Alt+Left, Alt+Right | Previous word, save and go to the next |
| Alt+L | Play the selected word |
| F11, Esc | Full-screen preview |
| Ctrl+O, Ctrl+S | Add audio, save a portable project |

The phonetic review editor is in the macOS app only. The browser studio
remains available with `./start.sh --browser` and uses Python.
