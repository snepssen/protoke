# Protoke on Windows

The Windows studio is a WPF window over the same native core as the Mac and
Linux studios. It starts `protoke.exe`, which recognises, times, composes and
exports. Neither uses Python. The window compiles, and its workspace code
passes a check against the engine on a Mac. **Neither the window nor the
Swift core has run on Windows yet.**

## Start the studio

Install [Swift 6.2](https://www.swift.org/install/windows/), Rust 1.91 and
the [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0), plus
FFmpeg with libass support. eSpeak NG is optional, for sounds inside words.

For recognition, fetch the pinned ONNX Runtime once and name it:

```bat
for /f "delims=" %L in ('python scripts\fetch_runtime.py windows-x64 onnx') do set PROTOKE_ONNX_LIBRARY=%L
.\windows\start.bat
```

Python is only needed for that download script. The root `start.bat` still
opens the local web studio, which does use Python.

## Workflow

The composition preview stays in place in every workspace.

1. **Media** adds songs, folders and saved projects, and pairs artwork,
   lyrics and stems. **Prepare** recognises and analyses them.
2. **Sync** corrects words on the waveform or by typing times. Changing the
   selection does not save a word; **Save Timing** does, and so do saving,
   exporting and changing workspace or song.
3. **Studio** holds the look, Auto Director, character and effects.
4. **Export** chooses the renderer, settles existing files and shows progress.

**Settings** has model downloads, diagnostics, and statistics with presets.

## Check the workspace without its window

`dotnet run --project windows\Protoke.Check -- PROTOKE_TOOL PROJECT_FOLDER WORK_FOLDER`
opens a copy of a project, edits, saves, relinks and exports it.

