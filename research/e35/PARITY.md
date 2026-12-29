# What works where

State of 2026-12-23, Windows recognition of 2026-12-29. **Run** means it was used on that system: macOS on an M1 MacBook Pro, Linux in an arm64
virtual machine with software Vulkan. **Hosted** means an automatic check did it on GitHub's x64 Windows Server
machine, with a software adapter and no person at the window. **Not tried** means it is built for that system and no
check has used it there.

| Capability | macOS | Linux | Windows |
|---|---|---|---|
| Works without Python | Run | Run | Hosted |
| Recognition, music-lyrics timing | Run (MLX, ONNX) | Run (ONNX) | Speech model hosted (ONNX), lyrics model not tried |
| Phonemes, sounds inside words | Run | Not run: eSpeak NG is not in the test machine | Phonemes hosted since 2.0.1. Before that their result was lost. Highlighting not tried |
| Vocal separation, supplied stems | Run | Run | Not tried |
| Managed model downloads | Run | Command line only | Not tried |
| Projects, timing, looks, Auto Director | Run | Run | Hosted |
| E28 workspace with permanent preview | Run | Run | Its state and actions: hosted, 26 of 26 steps. The window itself: only opened |
| Phonetic review editor | Run | Mac only | Mac only |
| Curved visor, effects, proof clips | Run (Metal) | Run (software Vulkan) | Renderer tests hosted (software adapter) |
| Compatibility export | Run | Run | Not tried |
| Hardware GPU and encoder | Run | Not verified | Not verified |
| Package | Built for Apple silicon and Intel | Built and opened for x64 (hosted) and arm64 | Built and opened (hosted) |
| Hosted CI | Intel passes. No Apple silicon machine was free. That build is tested on an M1 Mac instead | x64 passes | x64 passes |
| Experimental acoustic pilot | Private use only | No | No |
