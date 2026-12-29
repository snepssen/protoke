#!/bin/bash
set -euo pipefail

native="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$native")"
action="${1:-}"
if [[ -n "$action" && "$action" != "--open" ]]; then
    echo "Usage: $0 [--open]" >&2
    exit 2
fi
if ! command -v swift >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
    echo "Install the Xcode command line tools with xcode-select --install." >&2
    exit 1
fi

if [[ -n "${PROTOKE_MLX_SWIFT:-}" && "$PROTOKE_MLX_SWIFT" != 1 ]]; then
    # SwiftPM and this script would read a relative path from different folders.
    PROTOKE_MLX_SWIFT="$(cd "$PROTOKE_MLX_SWIFT" && pwd)"
    export PROTOKE_MLX_SWIFT
    # The app reports and caches by this release, so no other may be built in.
    release=19601207e9a0de51e03ee6ec0c3c5f3784275075
    if [[ "$(git -C "$PROTOKE_MLX_SWIFT" rev-parse HEAD 2>/dev/null)" != "$release" ]]; then
        echo "PROTOKE_MLX_SWIFT must be a checkout of MLX Swift 0.32.3 ($release)." >&2
        exit 1
    fi
fi

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$native/.build/clang-cache}"
build=(swift build --build-system native --package-path "$native" -c release)
if [[ -n "${PROTOKE_SWIFT_SCRATCH:-}" ]]; then
    build+=(--scratch-path "$PROTOKE_SWIFT_SCRATCH")
fi
"${build[@]}" --product ProtokeMac
"${build[@]}" --product protokealign
"${build[@]}" --product protokepilot
"${build[@]}" --product protokerender
"${build[@]}" --product protoke
if [[ -n "${PROTOKE_MLX_SWIFT:-}" ]]; then
    "${build[@]}" --product protokehear
fi
bin="$("${build[@]}" --show-bin-path)"
mkdir -p "$native/dist"
staging="$(mktemp -d "$native/dist/.build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
contents="$staging/Protoke.app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"
cp "$bin/ProtokeMac" "$contents/MacOS/ProtokeMac"
cp "$bin/protokealign" "$contents/MacOS/protokealign"
# Local builds can retain a previously qualified acoustic helper byte for byte.
cp "${PROTOKE_QUALIFIED_PILOT:-$bin/protokepilot}" "$contents/MacOS/protokepilot"
cp "$bin/protokerender" "$contents/MacOS/protokerender"
cp "$bin/protoke" "$contents/MacOS/protoke"
# Speech recognition, separation and acoustic analysis open this library.
if [[ -n "${PROTOKE_ONNX_LIBRARY:-}" ]]; then
    mkdir -p "$contents/Frameworks" "$contents/Resources/Licenses"
    cp "$PROTOKE_ONNX_LIBRARY" "$contents/Frameworks/libonnxruntime.dylib"
    chmod 755 "$contents/Frameworks/libonnxruntime.dylib"
    cp "$native/Sources/ProtokeOnnx/ONNX-Runtime-LICENSE.txt" "$contents/Resources/Licenses/ONNX-Runtime-LICENSE.txt"
    codesign --force --sign - "$contents/Frameworks/libonnxruntime.dylib"
fi
# FFmpeg, FFprobe, libass and eSpeak NG from scripts/media_tools.py. Without them the app uses Homebrew's.
# With them the app contains GPL software, which has conditions of its own when it is passed on.
if [[ -n "${PROTOKE_MEDIA_TOOLS:-}" ]]; then
    mkdir -p "$contents/Frameworks" "$resources/Licenses"
    cp -R "$PROTOKE_MEDIA_TOOLS/Helpers" "$contents/Helpers"
    cp -R "$PROTOKE_MEDIA_TOOLS/Frameworks/Media" "$contents/Frameworks/Media"
    cp -R "$PROTOKE_MEDIA_TOOLS/Licenses/Media" "$resources/Licenses/Media"
    cp "$PROTOKE_MEDIA_TOOLS/media-tools.json" "$resources/media-tools.json"
    cp -R "$PROTOKE_MEDIA_TOOLS/espeak-ng-data" "$resources/espeak-ng-data"
    chmod -R u+w "$resources/Licenses/Media"
fi
# Speech recognition on Apple silicon's GPU: the tool and MLX's compiled shaders.
if [[ -n "${PROTOKE_MLX_SWIFT:-}" ]]; then
    mlx="$PROTOKE_MLX_SWIFT"
    if [[ "$mlx" == 1 ]]; then
        mlx="${PROTOKE_SWIFT_SCRATCH:-$native/.build}/checkouts/mlx-swift"
    fi
    cp "$bin/protokehear" "$contents/MacOS/protokehear"
    "$native/mlx-library.sh" "$mlx" "$contents/Resources" >/dev/null
    codesign --force --sign - "$contents/Resources/mlx-swift_Cmlx.bundle"
    numerics="$(dirname "$mlx")/swift-numerics"
    licenses="$contents/Resources/Licenses"
    mkdir -p "$licenses"
    cp "$native/Sources/ProtokeMLX/LICENSE-parakeet-mlx.txt" "$licenses/parakeet-mlx-LICENSE.txt"
    cp "$mlx/LICENSE" "$licenses/MLX-Swift-LICENSE.txt"
    cp "$mlx/ACKNOWLEDGMENTS.md" "$licenses/MLX-Swift-ACKNOWLEDGMENTS.txt"
    cp "$mlx/Source/Cmlx/mlx/LICENSE" "$licenses/MLX-LICENSE.txt"
    cp "$mlx/Source/Cmlx/mlx/ACKNOWLEDGMENTS.md" "$licenses/MLX-ACKNOWLEDGMENTS.txt"
    cp "$mlx/Source/Cmlx/mlx-c/LICENSE" "$licenses/MLX-C-LICENSE.txt"
    cp "$mlx/Source/Cmlx/fmt/LICENSE" "$licenses/fmt-LICENSE.txt"
    cp "$mlx/Source/Cmlx/json/LICENSE.MIT" "$licenses/nlohmann-json-LICENSE.txt"
    cp "$mlx/Source/Cmlx/metal-cpp/LICENSE.txt" "$licenses/metal-cpp-LICENSE.txt"
    cp "$numerics/LICENSE.txt" "$licenses/Swift-Numerics-LICENSE.txt"
    chmod -R u+w "$licenses"
fi
if [[ -n "${PROTOKE_PORTABLE_BINARY:-}" ]]; then
    cp "$PROTOKE_PORTABLE_BINARY" "$contents/MacOS/protoke-render"
    codesign --force --sign - "$contents/MacOS/protoke-render"
fi
cp "$native/Resources/Protoke.icns" "$contents/Resources/Protoke.icns"
cp "$root/LICENSE" "$resources/LICENSE.txt"

revision="$(git -C "$root" rev-parse HEAD 2>/dev/null || true)"
version="$(awk -F '"' '/^version *=/ {print $2; exit}' "$root/pyproject.toml")"
printf '{"version":"%s","commit":"%s","variant":"macos-%s"}\n' \
    "$version" "$revision" "$(uname -m)" > "$resources/build-info.json"

plist="$contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleDevelopmentRegion -string en "$plist"
plutil -insert CFBundleExecutable -string ProtokeMac "$plist"
plutil -insert CFBundleIconFile -string Protoke.icns "$plist"
plutil -insert CFBundleIdentifier -string local.protoke.studio "$plist"
plutil -insert CFBundleName -string Protoke "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
plutil -insert NSHighResolutionCapable -bool YES "$plist"
# For a service on this Mac that a developer names in PROTOKE_BACKEND.
plutil -insert NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$plist"
# The Intel linker leaves programs unsigned. A signed one, such as the qualified helper, stays byte for byte.
for program in "$contents"/MacOS/*; do
    # Signing the main program signs the app around it, which comes last.
    [[ "$program" == */ProtokeMac ]] && continue
    codesign --display "$program" 2>/dev/null || codesign --force --sign - "$program"
done
codesign --force --sign - "$staging/Protoke.app"
destination="$native/dist/Protoke.app"
# Build and sign in staging so a compiler failure leaves the existing app usable.
if [[ -e "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
if ! mv "$staging/Protoke.app" "$destination"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$destination"
    fi
    exit 1
fi
echo "$destination"
if [[ "$action" == "--open" ]]; then
    open "$destination"
fi
