# Dependencies and licences

| Part | Terms | In our packages | State |
|---|---|---|---|
| Protoke | MIT | Yes | Clear |
| ONNX Runtime 1.24.2 | MIT, with notices | Yes, pinned by checksum | Clear |
| MLX Swift, Swift Numerics, parakeet-mlx (ported) | MIT, Apache 2.0 | Mac on Apple silicon | Clear |
| Swift runtime | Apache 2.0 with runtime exception | Linux, Windows | Clear |
| .NET Desktop Runtime | MIT | Windows | Clear. The recipe adds its notices |
| libass and 18 parts it needs, from MSYS2 | ISC; the others MIT-like, LGPL or GPL with runtime exception | Windows, as separate files with their texts | **Open**: check each text before a release, and offer the source of the LGPL parts |
| Rust crates of the portable renderer | Several | Linux, Windows | Clear. 82 crates in the arm64 archive, each with its licence in the inventory and its text in `Licenses/rust` |
| FFmpeg with x264, libass | GPL for this build | In the Mac app, built by `scripts/media_tools.py` | Settled in E51: licences in the app, complete source published beside it |
| eSpeak NG | GPL 3 | In the Mac app, as a separate program | Settled in E51 like FFmpeg. Elsewhere installed by the user; optional |
| Speech, phoneme and music-lyrics models | As pinned in the model catalogue | No, managed downloads | See the catalogue |
| Vocal separation model | None stated. Its developers let other apps use their models with credit | No, managed download | Optional and credited, never passed on (E51) |
| Acoustic pilot weights | Trained partly on NUS-48E, research only | Never | Private research only |
