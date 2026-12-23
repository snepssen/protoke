#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source ./env.sh
out="${1:-$R/runs/e17}"
(cd "$SOUND_RUN" && shasum -c primary.sha256 && shasum -c study.sha256) > /dev/null
(cd "$R/runs/e15" && shasum -c results.sha256) > /dev/null
(cd "$R/runs/e16" && shasum -c results.sha256) > /dev/null
mkdir -m 700 "$out"
mkdir -m 700 "$out/nested"
/usr/bin/time -l "$P" -u upstream.py "$out/nested" 2> "$out/upstream-cost.log"
for step in experiment followup17 diagnostics controls17; do
    "$P" -u "$step.py" "$out"
done
if [[ "${E17_NATIVE_PARITY:-1}" == 1 ]]; then
    "$P" -u parity.py "$out"
fi
"$P" -u verify17.py "$out"
(cd "$out" && find . -type f ! -name results.sha256 ! -name state-parity | LC_ALL=C sort |
    while read -r file; do shasum -a 256 "$file"; done > results.sha256)
