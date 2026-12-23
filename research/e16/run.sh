#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
(cd "$SOUND_RUN" && shasum -c primary.sha256 && shasum -c study.sha256) > /dev/null
(cd "$R/runs/e14" && shasum -c results.sha256 && shasum -c primary.sha256) > /dev/null
(cd "$R/runs/e15" && shasum -c results.sha256) > /dev/null
out="${1:-$R/runs/e16}"
mkdir -m 700 "$out"
"$P" -u experiment.py "$out"
for step in benchmark rank attributes probes controls language figures verify16; do
    "$P" -u "$step.py" "$out"
done
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort | while read -r file; do
    shasum -a 256 "$file"
done > results.sha256)
