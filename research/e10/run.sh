#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${PROTOKE_RESEARCH_ROOT:?set the research directory}"
export E10_DIR=${E10_DIR:-"$PROTOKE_RESEARCH_ROOT/runs/e10"}
export PYTHONPATH="$PWD/../e9:$PWD/../../scripts:$PWD/../..:${STEM_FORGE_WORKER:?set the Stem Forge worker directory}"
export HF_HUB_OFFLINE=1 PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
python="${E9_PYTHON:-python3}"
mkdir -p "$E10_DIR"
case "${1:-open}" in
  open) exec "$python" inspect_cases.py --serve --open ;;
  serve) exec "$python" inspect_cases.py --serve ;;
  test) exec "$python" -m unittest -v test_graph test_expression ;;
  pilot)
    bash fetch.sh
    sums="$PWD/new.sha256"
    (cd "$E10_DIR" && shasum -a 256 -c "$sums")
    "$python" continuity.py pilot ;;
  evaluate)
    : "${E10_ALIGN:?set the path to protokealign}"
    "$python" continuity.py evaluate
    "$python" native_words.py
    "$python" recovery.py
    "$python" bridge.py
    "$python" performance.py ;;
  visuals)
    : "${E10_RENDER:?set the path to protokerender}"
    : "${SUNO_PRODUCTION:?set the Suno Production directory}"
    baseline=$(mktemp -d)
    trap 'rm -f "$baseline/face_render.py" "$baseline/face_visemes.py"; rmdir "$baseline"' EXIT
    for src in face_render.py face_visemes.py; do git show "eba2762:$src" > "$baseline/$src"; done
    PYTHONPATH="$baseline:$PYTHONPATH" "$python" transition.py before
    "$python" transition.py after
    "$python" motion_check.py after
    for step in native arrangement passages articulation visor dynamics validate inspect_cases; do "$python" "$step.py"; done ;;
  *) echo "Use pilot, evaluate, visuals, test, serve or open" >&2; exit 2 ;;
esac
