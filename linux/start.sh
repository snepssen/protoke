#!/bin/sh
set -eu

native="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
root="$(dirname "$native")"

if [ "$(uname -s)" != Linux ]; then
    echo "The GTK studio requires Linux. Use ./start.sh from the repository on macOS." >&2
    exit 1
fi
if ! command -v swift >/dev/null 2>&1 || ! command -v pkg-config >/dev/null 2>&1 || ! pkg-config --atleast-version=4.4 gtk4; then
    echo "Build requirements are Swift 6, pkg-config, and GTK 4.4 or later development files." >&2
    echo "On Ubuntu and Debian, install pkg-config and libgtk-4-dev through your package manager." >&2
    exit 1
fi
if ! pkg-config --exists gstreamer-1.0; then
    echo "Build requirements include the GStreamer development package (libgstreamer1.0-dev on Debian and Ubuntu)." >&2
    exit 1
fi

if [ -z "${PROTOKE_PORTABLE_RENDER:-}" ] && command -v cargo >/dev/null 2>&1; then
    if CARGO_TARGET_DIR="$root/portable/target" cargo build --manifest-path "$root/portable/Cargo.toml" --locked --release; then
        export PROTOKE_PORTABLE_RENDER="$root/portable/target/release/protoke-render"
    fi
fi

# The window looks for its tools beside itself, and for ONNX Runtime in lib.
swift build --package-path "$native" -c release --product protoke
swift build --package-path "$native" -c release --product protokealign
swift build --package-path "$native" -c release --product ProtokeGTK
bin="$(swift build --package-path "$native" -c release --show-bin-path)"
if [ -n "${PROTOKE_ONNX_LIBRARY:-}" ]; then
    lib="$(dirname "$(cd "$bin" && pwd -P)")/lib"
    mkdir -p "$lib"
    cp "$PROTOKE_ONNX_LIBRARY" "$lib/libonnxruntime.so"
elif [ ! -e "$bin/lib/libonnxruntime.so" ]; then
    echo "Lyrics cannot be recognised in this build. See linux/README.md for ONNX Runtime." >&2
fi
exec "$bin/ProtokeGTK" "$@"
