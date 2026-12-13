#!/bin/bash
set -euo pipefail

destination="$1"
version=b6.1.1
case "$(uname -m)" in
    arm64)
        arch=arm64
        ffmpeg_sha=8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa
        ffprobe_sha=d986a8ec7b030899fe66a8a288ed809a3543338705a3ce178cfb85869c5d80be
        ;;
    x86_64)
        arch=x64
        ffmpeg_sha=929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106
        ffprobe_sha=d4da574d6e2e197bd259b47d69cf262df9e312af24ad960444f6d806d3d4c186
        ;;
    *) echo "Unsupported macOS architecture." >&2; exit 1 ;;
esac
mkdir -p "$destination"
cd "$destination"
for app in ffmpeg ffprobe; do
    sha="$ffmpeg_sha"
    if [[ "$app" == ffprobe ]]; then sha="$ffprobe_sha"; fi
    url="https://github.com/eugeneware/ffmpeg-static/releases/download/$version/$app-darwin-$arch.gz"
    curl --fail --location --silent --show-error --retry 3 --max-time 120 "$url" --output "$app.gz"
    printf '%s  %s\n' "$sha" "$app.gz" | shasum -a 256 -c
    gzip -dc "$app.gz" > "$app"
    chmod +x "$app"
    rm "$app.gz"
done
