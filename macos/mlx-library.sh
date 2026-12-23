#!/bin/bash
# Compile MLX's GPU library, which SwiftPM cannot, into the resource bundle MLX
# looks for: beside a tool, or in an app's Resources folder.
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "Usage: $0 MLX_SWIFT_CHECKOUT OUTPUT_FOLDER" >&2
    exit 2
fi
shaders="$1/Source/Cmlx/mlx-generated/metal"
if [[ ! -d "$shaders" ]]; then
    echo "No MLX shaders in $1" >&2
    exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# MLX's own flags: fast maths would change the numbers.
while IFS= read -r file; do
    xcrun -sdk macosx metal -x metal -fno-fast-math -Wno-c++17-extensions -Wno-c++20-extensions \
        -mmacosx-version-min=14.0 -I"$shaders" -c "$file" -o "$work/$(basename "$file" .metal).air"
done < <(find "$shaders" -name "*.metal" | sort)
bundle="$2/mlx-swift_Cmlx.bundle/Contents"
mkdir -p "$bundle/Resources"
xcrun -sdk macosx metallib "$work"/*.air -o "$bundle/Resources/default.metallib"
plutil -create xml1 "$bundle/Info.plist"
plutil -insert CFBundleIdentifier -string mlx-swift.Cmlx.resources "$bundle/Info.plist"
plutil -insert CFBundleName -string mlx-swift_Cmlx "$bundle/Info.plist"
plutil -insert CFBundlePackageType -string BNDL "$bundle/Info.plist"
echo "$2/mlx-swift_Cmlx.bundle"
