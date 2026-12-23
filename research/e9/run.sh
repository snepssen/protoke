#!/bin/bash
# Keep research-only packages out of the signed studio and off its import path.
set -euo pipefail
cd "$(dirname "$0")"
: "${PROTOKE_RESEARCH_ROOT:?set the SSD research root}"
export E9_DIR=${E9_DIR:-"$PROTOKE_RESEARCH_ROOT/runs/e9"}
export PYTHONPATH="${STEM_FORGE_WORKER:?set the path to the Stem Forge worker}:$PWD/../../scripts"
export PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
python="${E9_PYTHON:-python3}"
mkdir -p "$E9_DIR"
case "${1:-open}" in
  open) exec "$python" microscope.py --open ;;
  serve) exec "$python" microscope.py ;;
  test) exec "$python" -m unittest -v test_e9 ;;
  benchmark)
    for step in scoring model compare transfer songs audit figures freeze; do
      echo "Running $step"
      "$python" "$step.py"
    done ;;
  *) echo "Use open, serve, test or benchmark" >&2; exit 2 ;;
esac
