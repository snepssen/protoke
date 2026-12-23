#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:-$R/runs/e19}"
for prior in e16 e17 e18; do
    (cd "$R/runs/$prior" && shasum -c results.sha256) > /dev/null
done
mkdir -m 700 "$out"
"$P" -u verify19.py freeze "$out"
for step in audit19 internal19 hierarchy19 controls19 preview19 verify19; do
    "$P" -u "$step.py" "$out"
done
"$P" -u tables19.py "$out" > "$out/RESULTS.md"
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
