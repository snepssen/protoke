#!/bin/bash
# Build and launch the native macOS studio from Finder.
cd "$(dirname "$0")" || exit 1
exec ./start.sh "$@"
