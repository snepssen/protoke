# E35 handover

Branch `protoke-2` on GitHub. The private history stays on `claude/protoke-e30`. Outputs are in `$R/e35`, logs in `$R/e35/checks`. Mac commands: see the E34 handover.

Linux, on Ubuntu 24.04 with Swift 6, GTK 4, GStreamer, FFmpeg and Mesa's software Vulkan:

    swift test --package-path macos
    swift build --package-path linux -c release --product protoke
    swift build --package-path linux -c release --product ProtokeGTK -Xswiftc -DPROTOKE_FRONTEND_CHECK
    cargo build --release --locked --manifest-path portable/Cargo.toml

Put `protoke` and `protoke-render` in one folder, then run the workflow without Python:

    PROTOKE_GPU_SOFTWARE=1 python3 scripts/native_only_check.py TOOLS --work FOLDER --project PROJECT

- PROJECT is a saved project, or a folder with a song and its `.words.json`.
- The window: `$R/e35/gtkbuild.sh LOG`, then `$R/e35/gtkrun.sh NAME`. It drives 29 steps and brings pictures to `$R/e35/gtk/NAME`. `linux.sh` syncs the source into the virtual machine and runs a command there.
- Recognition needs `libonnxruntime.so` in `lib` beside the tools' folder: `scripts/fetch_runtime.py linux-arm64 FOLDER`.
- New songs: `--song SONG` instead of `--project`. `$R/e35/variants.py` tries a sheet, a stem and stopping.
- `$R/e35/metal_compare.py` compares the portable renderer with Metal.
- `$R/e35/linux_preview_check.py`, `small_preview.py` and `package_linux.py` cover previews, small frames and the package.
- Swift on Linux gives up on long `+` chains of arrays. Split them.

Windows code on the Mac, with the .NET SDK in `Research/Protoke/deps` through `$R/e35/dotnet.sh`:

    dotnet build windows/Protoke.Windows/Protoke.Windows.csproj -c Release -p:EnableWindowsTargeting=true
    dotnet run --project windows/Protoke.Check -- PROTOKE_TOOL PROJECT_FOLDER WORK_FOLDER

- `$R/e35/engine-check.sh` runs that check in its own home folder. Copy the tools, do not link them. Apple's subject
  detection cannot finish in a substitute home, so artwork that was never analysed costs 28 s each time.
- `$R/e35/roundtrip.sh` takes an edited project from the Mac to Linux and back.
- `$R/e35/pack.py` runs `release.py build` in the container. It needs Cargo and the crates (`/work/rust`, `/work/cargo`).
- After adding a file to `macos/`, delete `release.yaml` in the Linux build folder. SwiftPM keeps the old plan.

One system on GitHub's machines, tests and package included:

    gh workflow run tests.yml --ref BRANCH -f comprehensive=true -f only=windows-x64

`only` also takes `linux-x64`, `macos-x64` and `macos-arm64`. Without it all four run, with Python 3.10 and the
release rehearsal. Apple silicon machines are scarce there, and a job that finds none ends as cancelled.

## Next

1. Someone to use the Windows window by hand: file dialogs, drag and drop, sound, model downloads and recognition.
2. eSpeak NG on Linux and Windows, physical graphics cards, hardware encoders.
3. The user's decisions: FFmpeg's GPL build, the separation model, signing. See [LICENCES.md](LICENCES.md).
