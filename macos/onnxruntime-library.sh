#!/bin/bash
# Link the ONNX Runtime library the app bundles from Microsoft's static macOS
# release (the xcframework that voice-core and speech-core already fetch).
# The music-lyrics model is quantised, and its timing was measured on 1.24.2:
# other versions round it differently, so keep that version unless the timing
# comparison in research/e33 is repeated.
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "Usage: $0 ONNXRUNTIME.xcframework OUTPUT.dylib" >&2
    exit 2
fi
archive="$1/macos-arm64_x86_64/onnxruntime.framework/Versions/A/onnxruntime"
if [[ ! -f "$archive" ]]; then
    echo "No macOS library in $1" >&2
    exit 1
fi
if ! strings -a -arch "$(uname -m)" "$archive" | grep -x "1.24.2" >/dev/null; then
    echo "This is not ONNX Runtime 1.24.2, the version the models were checked with." >&2
    exit 1
fi
clang++ -arch "$(uname -m)" -mmacosx-version-min=14.0 -dynamiclib -install_name @rpath/libonnxruntime.dylib \
    -Wl,-force_load,"$archive" -Wl,-dead_strip -Wl,-exported_symbol,_OrtGetApiBase \
    -framework Foundation -framework CoreML -framework Accelerate -o "$2"
