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

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$native/.build/clang-cache}"
build=(swift build --build-system native --package-path "$native" -c release)
if [[ -n "${PROTOKE_SWIFT_SCRATCH:-}" ]]; then
    build+=(--scratch-path "$PROTOKE_SWIFT_SCRATCH")
fi
"${build[@]}" --product ProtokeMac
"${build[@]}" --product protokealign
"${build[@]}" --product protokerender
bin="$("${build[@]}" --show-bin-path)"
mkdir -p "$native/dist"
staging="$(mktemp -d "$native/dist/.build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
contents="$staging/Protoke.app/Contents"
backend="$contents/Resources/Backend"
mkdir -p "$contents/MacOS" "$backend"
cp "$bin/ProtokeMac" "$contents/MacOS/ProtokeMac"
cp "$bin/protokealign" "$contents/MacOS/protokealign"
cp "$bin/protokerender" "$contents/MacOS/protokerender"
if [[ -n "${PROTOKE_PORTABLE_BINARY:-}" ]]; then
    cp "$PROTOKE_PORTABLE_BINARY" "$contents/MacOS/protoke-render"
    codesign --force --sign - "$contents/MacOS/protoke-render"
fi
cp "$native/Resources/Protoke.icns" "$contents/Resources/Protoke.icns"
cp "$root"/*.py "$root/index.html" "$root/requirements.txt" "$root/LICENSE" "$backend/"
for module in separate transcribe workshop; do
    mkdir "$backend/$module"
    cp "$root/$module"/*.py "$backend/$module/"
done

revision="$(git -C "$root" rev-parse HEAD 2>/dev/null || true)"
version="$(awk -F '"' '/^version *=/ {print $2; exit}' "$root/pyproject.toml")"
printf '{"version":"%s","commit":"%s","variant":"macos-%s"}\n' \
    "$version" "$revision" "$(uname -m)" > "$backend/build-info.json"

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
plutil -insert NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$plist"
plutil -insert ProtokeDevelopmentRoot -string "$root" "$plist"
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
