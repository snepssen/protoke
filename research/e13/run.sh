#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${PROTOKE_RESEARCH_ROOT:?provide the existing research root}"
: "${E13_DIR:?provide a separate scratch output directory}"
: "${STEM_FORGE_WORKER:?provide the existing worker path}"
R="$PROTOKE_RESEARCH_ROOT"
export E9_DIR="$R/runs/e9" E10_DIR="$R/runs/e10" E11_DIR="$R/runs/e11" E12_DIR="$R/runs/e12"
export PYTHONPATH="$PWD/../e12:$PWD/../e11:$PWD/../e10:$PWD/../e9:$PWD/../../scripts:$PWD/../..:$STEM_FORGE_WORKER"
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 HF_HUB_OFFLINE=1 PYTHONDONTWRITEBYTECODE=1
P="${E9_PYTHON:-python3}"
mkdir -p "$E13_DIR/tmp"
export TMPDIR="$E13_DIR/tmp"
case "${1:-benchmark}" in
benchmark)
 (cd "$R/benchmarks/2026-12-17-e12" && shasum -c results.sha256 > "$E13_DIR/verified.log")
 "$P" experiment.py dev
 "$P" initials.py dev
 "$P" freeze.py
 "$P" experiment.py evaluation
 "$P" initials.py evaluation
 "$P" recurrence.py
 "$P" controls.py
 "$P" ownership_audit.py
 "$P" report.py
 "$P" -m unittest -v test_e13 ;;
listening)
 "$P" listening.py
 cp Annotate.html ANNOTATION.md sounds.css sounds.js Transition.html TRANSITION.md "$E13_DIR/Listening/"
 node check-transition.cjs
 node check.cjs ;;
verify)
 "$P" freeze.py
 "$P" -m unittest -v test_e13 ;;
*) exit 2 ;;
esac
