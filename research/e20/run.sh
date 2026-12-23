#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:-$R/runs/e20}"
for prior in e19 e18 e17; do
    (cd "$R/runs/$prior" && shasum -c results.sha256) > /dev/null
done
mkdir -m 700 "$out"
"$P" -u verify20.py freeze "$out"
for step in audit20 song20 internal20 family20 controls20 preview20 verify20; do
    "$P" -u "$step.py" "$out"
done
"$P" -u tables20.py "$out" > "$out/RESULTS.md"
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
