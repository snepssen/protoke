# Protoke on Windows

The native Windows studio uses WPF and starts the same Python and FFmpeg
render engine as the other Protoke studios. It builds from source for x64
and ARM64. The native interface is awaiting hands-on Windows testing.

## Start the studio

Install the .NET 10 SDK, Python 3.10 or later, and FFmpeg with libass support.
[.NET 10 SDK download](https://dotnet.microsoft.com/download/dotnet/10.0)

Run `.\setup.bat` from the checkout if you need to install Protoke's render
dependencies and transcription engine. An existing timed transcript can
take the place of transcription.

```bat
.\windows\start.bat
```

The launcher prefers `.venv\Scripts\python.exe` when available. Set
`PROTOKE_PYTHON` to an interpreter path to override it. You can pass audio
paths to the launcher. The root `start.bat` still opens the local web studio.

## Native workflow

1. **Files** adds individual songs or a folder, matches companion files, and
   lets you choose artwork, lyrics, a destination, and the face per song.
2. **Look** sets format, font, lyric size, seasonal or custom colours, and
   randomised active lines. In **Motion & Light**, choose one effect or
   curate the Shuffle list. Tune speed and strength for frame motion, edge
   lighting, and hue shifts independently, and select the equaliser layout
   and tempo. Use **Audition Effects** for a short proof. Extreme Strobe is
   opt-in, with a strobe-free audition available. In **Face & Audio**,
   **Edit Face…** previews the overlay on your artwork. Choose a solid or
   LED style, adjust placement, colour, glow, size, motion and blink timing,
   or fine-tune the eyes, mouth and contours in **Advanced Shape**. Save
   custom expressions to reuse them. **Process Queue** prepares the tracks
   using the selected look and transcription options.
3. **Sync** lets you drag or trim word boxes on a waveform, or type the
   start and end times. Selecting another word saves the edit and keeps the
   zoom. Audition at 0.5× or 1× and open a short render proof in your media
   player.
4. **Review & Export** shows each destination and lets you resolve existing
   files before rendering. Stop a job, retry failures, or resume unfinished
   work from the queue.

## Render statistics and presets

Open **Stats** at the top of the studio to see your most-used effects and
looks from completed exports. **Selected effects** counts your choices,
including Shuffle. **Effects in exports** counts the effects that actually
appeared. Use **Save Preset…** on a popular look to keep its palette, Motion
& Light controls, face styling and other render settings. **Apply** loads
the look into an editable queue. Use the **Face** toggle in Files to enable
the overlay per song and opt into Extreme Strobe separately.
