#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:-$R/runs/e18}"
(cd "$R/runs/e16" && shasum -c results.sha256) > /dev/null
(cd "$R/runs/e17" && shasum -c results.sha256) > /dev/null
mkdir -m 700 "$out"
"$P" -u verify18.py freeze "$out"
for step in acoustics18 align18 internal18 evaluate18 discover18 gate18 verify18; do
    "$P" -u "$step.py" "$out"
done
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
