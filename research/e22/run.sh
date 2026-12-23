#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:?Supply a new output directory under the local research volume}"
mkdir -m 700 "$out"
"$P" -u ../e20/verify20.py "$R/runs/e20" "$R/runs/e20-verified"
"$P" -u ../e21/verify21.py "$R/runs/e21" "$R/runs/e21-verified"
for step in experiment22 controls22 native22 orthography22 figures22 preview22 benchmark22 verify22; do
    "$P" -u "$step.py" "$out"
done
"$P" -u verify22.py freeze "$out"
if [[ "${E22_BROWSER:-1}" == 1 ]]; then
    node check-preview22.cjs "$out" "$out/browser.png"
fi
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
