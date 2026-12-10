# Protoke on Linux

Protoke’s native Linux studio uses GTK for its interface and file dialogs.
It shares the Swift API client, lyric timing limits, and Python/FFmpeg
render service with the macOS studio.

Install a Swift 6 toolchain, Python 3.10 or later, and FFmpeg with libass
support. On Debian and Ubuntu, install `pkg-config`, `libgtk-4-dev` (GTK 4.4
or later), and `libgstreamer1.0-dev`. For in-app playback, install
`gstreamer1.0-plugins-base` and `gstreamer1.0-plugins-good`.

From the checkout:

```sh
./linux/start.sh
```

Pass audio filenames to add them on launch. Companion artwork, lyric sheets
and existing transcripts are found beside the audio. The launcher prefers the
checkout's `.venv` if it exists. Run `./setup.sh` if you need a transcription
engine. `PROTOKE_PYTHON` can point at a different interpreter.

## Native workflow

- Add files or a folder, edit artwork and lyrics, choose the export folder,
  and enable the face per song.
- Choose lyric colours or a seasonal theme, randomise active lines and see
  the matching equaliser swatches.
- In **Motion & Light**, choose one frame effect or curate the Shuffle list.
  Adjust speed and strength for frame motion, edge lighting and hue shifts,
  choose automatic or manual BPM, and audition the effects. Extreme Strobe
  is opt-in. Effect previews open in your desktop media handler.
- Set format, typeface, lyric size, transcription engine and vocal separation.
- In **Face & Audio**, open **Edit Face** to preview and tune the overlay,
  choose an expression or LED matrix, and save your own expressions.
  Enable the face for individual songs in **Files**.
- Prepare the batch, then drag word boxes or trim their edges on the
  waveform. Selecting another word saves the edit and recentres the timeline
  at the chosen visible span. Audition at 0.5× or 1× and render a short proof.
  The proof opens in your desktop's media handler.
- Review destinations, resolve existing video conflicts, and export.
  Stop a job, retry failed items, or resume unfinished work within the queue.
- Open **Stats** to compare selected frame effects with effects that appeared
  in completed exports. Save popular render looks as named presets and apply
  them to an editable queue. Extreme Strobe requires a fresh opt-in after
  applying a render preset.

The Linux web studio remains available with `./start.sh --browser`.
