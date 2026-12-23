#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:?Supply a new private result path next to the prior research runs}"
mkdir -m 700 "$out"
export PROTOKE_SWIFT_SCRATCH="$R/runs/e23-build"
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
"$P" -u ../e22/verify22.py "$R/runs/e22" "$R/runs/e22-verified"
(cd "$R/runs/e22" && shasum -c results.sha256)
bash ../../macos/build.sh
for step in parity23 songs23 studio23 sources23 regression23 verify23; do
    "$P" -u "$step.py" "$out"
done
(cd "$out" && find . -type f ! -name results.sha256 | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
