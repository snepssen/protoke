#!/bin/sh
# Protoke installer for macOS and Linux.
#
#   curl -fsSL https://raw.githubusercontent.com/snepssen/protoke/main/install.sh | sh
#
# Read it before you run it:
#
#   curl -fsSL https://raw.githubusercontent.com/snepssen/protoke/main/install.sh | less
#
# In order, it asks GitHub for the latest release, downloads the archive for this
# computer, checks it against the checksums of the same release, and puts the app
# in place. It stops when a checksum is missing or wrong. It never asks for an
# administrator password and writes only to the folders it prints. Songs,
# projects, settings and downloaded models are not touched.
#
# On a Mac it also removes the download mark (com.apple.quarantine) from Protoke.
# The app is signed ad hoc and not notarised by Apple, so macOS would refuse to
# open it otherwise. The checksum above is then what tells you the file is ours.
#
# PROTOKE_VERSION=2.0.1 picks a release. PROTOKE_FROM=FOLDER installs from a
# folder with an archive and its SHA256SUMS, without the network.
set -eu

main() {
  repo="snepssen/protoke"
  printf '\n  Protoke\n\n'

  os=$(uname -s)
  arch=$(uname -m)
  case "$os" in
    Darwin)
      # A shell under Rosetta calls Apple silicon x86_64.
      [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] && arch=arm64
      case "$arch" in arm64) target=macos-arm64 ;; *) target=macos-x64 ;; esac
      system=$(sw_vers -productVersion)
      [ "${system%%.*}" -ge 14 ] || die "Protoke needs macOS 14 or later. This Mac has $system."
      ending=zip ;;
    Linux)
      case "$arch" in
        x86_64|amd64) target=linux-x64 ;;
        *) die "There is no Linux package for $arch, only for x86-64. It can be built from source." ;;
      esac
      ending=tar.gz ;;
    *) die "This installer is for macOS and Linux. On Windows, extract the ZIP from https://github.com/$repo/releases" ;;
  esac
  say "system:   $os $arch"

  work=$(mktemp -d) || die "Could not make a temporary folder."
  trap 'rm -rf "$work"' EXIT
  trap 'exit 1' INT TERM

  if [ -n "${PROTOKE_FROM:-}" ]; then
    cp "$PROTOKE_FROM/SHA256SUMS" "$work/SHA256SUMS" || die "There is no SHA256SUMS in $PROTOKE_FROM."
  else
    command -v curl >/dev/null 2>&1 || die "curl is needed and was not found."
    tag=${PROTOKE_VERSION:+v${PROTOKE_VERSION#v}}
    if [ -z "$tag" ]; then
      # GitHub answers with the newest published release, never a draft or a preview.
      tag=$(fetch "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1) || tag=
      [ -n "$tag" ] || die "No published release was found. See https://github.com/$repo/releases"
    fi
    say "release:  $tag"
    from="https://github.com/$repo/releases/download/$tag"
    fetch -o "$work/SHA256SUMS" "$from/SHA256SUMS" || die "Release $tag has no checksums. Nothing was installed."
  fi

  # The name comes from the checksums, so only a listed file can be installed.
  file=$(awk -v ending="-$target.$ending" 'NF == 2 && $2 ~ /^Protoke-[0-9.]+-/ && substr($2, length($2) - length(ending) + 1) == ending {print $2; exit}' "$work/SHA256SUMS")
  [ -n "$file" ] || die "This release has no package for $target. Nothing was installed."
  want=$(awk -v file="$file" '$2 == file {print $1; exit}' "$work/SHA256SUMS")
  say "package:  $file"
  if [ -n "${PROTOKE_FROM:-}" ]; then
    cp "$PROTOKE_FROM/$file" "$work/$file" || die "$file is not in $PROTOKE_FROM."
  else
    fetch -o "$work/$file" "$from/$file" || die "The download failed. Nothing was installed."
  fi
  if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$work/$file"); else got=$(shasum -a 256 "$work/$file"); fi
  [ "${got%% *}" = "$want" ] || die "The checksum does not match, so the file is not the published one. Nothing was installed."
  say "checksum: correct"

  mkdir "$work/new"
  if [ "$os" = Darwin ]; then install_mac; else install_linux; fi
}

say()   { printf '  %s\n' "$*"; }
die()   { printf '\n  %s\n\n' "$*" >&2; exit 1; }
fetch() { curl -fsSL --proto '=https' --retry 2 "$@"; }

# Put $1 at $2. What was there comes back if that fails, and goes away only afterwards.
replace() {
  if [ -e "$2" ]; then mv "$2" "$2.old-$$" || die "$2 could not be replaced."; fi
  if ! mv "$1" "$2"; then
    [ ! -e "$2.old-$$" ] || mv "$2.old-$$" "$2"
    die "Protoke could not be put at $2."
  fi
  rm -rf "$2.old-$$"
}

install_mac() {
  ditto -x -k "$work/$file" "$work/new" || die "The archive could not be opened."
  app="$work/new/Protoke/Protoke.app"
  codesign --verify --deep --strict "$app" 2>/dev/null || die "The app in the archive is damaged. Nothing was installed."
  place=${PROTOKE_APPLICATIONS:-/Applications}
  [ -w "$place" ] || place="$HOME/Applications"
  mkdir -p "$place"
  if pgrep -f "^$place/Protoke.app/Contents/MacOS/ProtokeMac" >/dev/null 2>&1; then
    die "Protoke is open. Quit it and run this again. Nothing was changed."
  fi
  xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
  replace "$app" "$place/Protoke.app"
  if ! codesign -dvv "$place/Protoke.app" 2>&1 | grep -q '^Authority=Developer ID'; then
    say "removed the download mark: this app is signed ad hoc, not notarised by Apple"
  fi
  printf '\n  Installed: %s\n  Open it from there, or run: open "%s"\n\n' "$place/Protoke.app" "$place/Protoke.app"
}

install_linux() {
  tar -xzf "$work/$file" -C "$work/new" || die "The archive could not be opened."
  data=${XDG_DATA_HOME:-$HOME/.local/share}
  place="$data/protoke-app"
  mkdir -p "$data/applications" "$HOME/.local/bin"
  replace "$work/new/Protoke" "$place"
  printf '#!/bin/sh\nexec "%s/Run-Protoke.sh" "$@"\n' "$place" > "$HOME/.local/bin/protoke-studio"
  chmod +x "$HOME/.local/bin/protoke-studio"
  cat > "$data/applications/protoke.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Protoke
Comment=Make karaoke and lyric videos from songs
Exec="$place/Run-Protoke.sh" %F
Terminal=false
Categories=AudioVideo;Audio;Video;
DESKTOP
  printf '\n  Installed: %s\n  Start it from the applications menu, or run: %s\n' "$place" "$HOME/.local/bin/protoke-studio"

  missing=
  for library in libgtk-4.so.1 libgstreamer-1.0.so.0 libcurl.so.4 libass.so.9 libvulkan.so.1; do
    ldd "$place/App/ProtokeGTK" 2>/dev/null | grep -q "$library => /" && continue
    { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q "$library" || missing="$missing $library"
  done
  for program in ffmpeg ffprobe; do command -v "$program" >/dev/null 2>&1 || missing="$missing $program"; done
  if [ -n "$missing" ]; then
    printf '\n  Still missing on this computer:%s\n  On Ubuntu 24.04 this installs what Protoke needs:\n\n' "$missing"
    printf '    sudo apt install ffmpeg libgtk-4-1 gstreamer1.0-plugins-base gstreamer1.0-plugins-good libcurl4t64 libass9 libvulkan1 mesa-vulkan-drivers\n'
  fi
  printf '\n'
}

# Everything is read before anything runs, so a download cut short does nothing.
main
