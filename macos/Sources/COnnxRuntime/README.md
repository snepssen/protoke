# ONNX Runtime's C API

The two `onnxruntime_*.h` headers are ONNX Runtime 1.24.2's, unchanged (MIT,
Microsoft; see `LICENSE`), copied from `voice-core`. The library is not linked:
`protoke_ort.c` opens it at run time, so tools that do not recognise speech
carry no dependency on it. Any runtime from 1.24 on works.
