#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:?Supply a new output directory on the research volume}"
(cd "$R/runs/e20" && shasum -c results.sha256) > /dev/null
mkdir -m 700 "$out"
mkdir -m 700 "$out/baseline-e20"
"$P" -u verify21.py freeze "$out"
"$P" -u ../e20/verify20.py "$R/runs/e20" "$R/runs/e20-verified"
"$P" -u ../e20/family20.py "$out/baseline-e20"
for step in identity21 adapt21 confidence21 continuity21 decoder21 figures21 summary21 verify21; do
    "$P" -u "$step.py" "$out"
done
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
