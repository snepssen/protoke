# What works where

State of 2026-12-23. **Run** means it was used on that system: macOS on an M1 MacBook Pro, Linux in an arm64
virtual machine with software Vulkan. **Written** means the code exists and has never been compiled for that system.
**Compiled** means built for Windows on the Mac and never opened.

| Capability | macOS | Linux | Windows |
|---|---|---|---|
| Works without Python | Run | Run | Written |
| Recognition, music-lyrics timing | Run (MLX, ONNX) | Run (ONNX) | Written (ONNX) |
| Phonemes, sounds inside words | Run | Not run: eSpeak NG is not in the test machine | Written |
| Vocal separation, supplied stems | Run | Run | Written |
| Managed model downloads | Run | Command line only | Compiled, not tried |
| Projects, timing, looks, Auto Director | Run | Run | Written |
| E28 workspace with permanent preview | Run | Run | Compiled. Its state and actions run on the Mac against the engine, 26 of 26 steps |
| Phonetic review editor | Run | Mac only | Mac only |
| Curved visor, effects, proof clips | Run (Metal) | Run (software Vulkan) | Written (wgpu) |
| Compatibility export | Run | Run | Written |
| Hardware GPU and encoder | Run | Not verified | Not verified |
| Package | Built | Built and run for arm64, not for x64 | Recipe only |
| Hosted CI | Workflow changed, not run | Workflow changed, not run | Workflow changed, not run |
| Experimental acoustic pilot | Private use only | No | No |
