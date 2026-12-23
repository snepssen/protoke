#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${PROTOKE_RESEARCH_ROOT:?set the external research root}"
: "${E11_DIR:?choose a writable E11 results directory}"
: "${STEM_FORGE_WORKER:?set the local worker directory}"
export E10_DIR="${E10_DIR:-$PROTOKE_RESEARCH_ROOT/runs/e10}"
export PYTHONPATH="$PWD/../e10:$PWD/../e9:$PWD/../../scripts:$PWD/../..:$STEM_FORGE_WORKER"
export HF_HUB_OFFLINE=1 PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
python="${E9_PYTHON:-python3}"
mkdir -p "$E11_DIR"
case "${1:-benchmark}" in
  benchmark)
    (cd "$PROTOKE_RESEARCH_ROOT/benchmarks/2026-12-16-e10" && shasum -a 256 -c results.sha256)
    "$python" replay.py | tee "$E11_DIR/replay.log"
    "$python" edges.py | tee "$E11_DIR/edges.log"
    "$python" local.py | tee "$E11_DIR/groups.log"
    "$python" songs11.py | tee "$E11_DIR/songs.log" ;;
  studio)
    : "${E10_RENDER:?set the qualified renderer}"
    : "${E11_APP:?set the new signed application bundle}"
    mkdir -p "$E11_DIR/final"
    if [[ "$E11_APP" != "$E11_DIR/final/Protoke.app" ]]; then
      ditto "$E11_APP" "$E11_DIR/final/Protoke.app"
    fi
    bin="$E11_DIR/final/Protoke.app/Contents/MacOS"
    "$python" studio.py qualified "$(dirname "$E10_RENDER")/ProtokeMac" export
    "$python" studio.py candidate "$bin/ProtokeMac" verify
    "$python" studio.py final "$bin/ProtokeMac" export
    cmp "$E11_DIR/final/12-visor.ass" "$E11_DIR/studio-input/Maybe One More.face.ass"
    "$python" studio.py reopen "$bin/ProtokeMac" prepare
    "$python" frames.py ;;
  clips)
    "$python" excerpts.py
    "$python" pairs.py
    "$python" isolate.py
    "$python" review.py
    "$python" cold.py ;;
  review) "$python" review.py
    node check.cjs | tee "$E11_DIR/browser-final.log" ;;
  report) "$python" collect.py ;;
  *) echo 'Expected benchmark, studio, clips, review or report' >&2; exit 2 ;;
esac
