#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${PROTOKE_RESEARCH_ROOT:?set the existing external research root}"
: "${E12_DIR:?choose a new run directory on the SSD}"
: "${STEM_FORGE_WORKER:?set the local worker directory}"
R="$PROTOKE_RESEARCH_ROOT"
export E10_DIR="${E10_DIR:-$R/runs/e10}" E11_DIR="$R/runs/e11"
export PYTHONPATH="$PWD/../e11:$PWD/../e10:$PWD/../e9:$PWD/../../scripts:$PWD/../..:$STEM_FORGE_WORKER"
export HF_HUB_OFFLINE=1 PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
P="${E9_PYTHON:-python3}"
T="$E12_DIR"
mkdir -p "$T/tmp"
export TMPDIR="$T/tmp"
M="$T/Protoke.app/Contents/MacOS"
case "${1:-benchmark}" in
benchmark)
  (cd "$R/benchmarks/2026-12-17-e11" && shasum -a 256 -c results.sha256)
  E11_DIR="$T/replay" bash ../e11/run.sh benchmark
  "$P" collect12.py replay
  "$P" evidence.py
  "$P" ownership.py fit
  cmp "$T/frozen.json" selector.json
  "$P" ownership.py evaluate
  "$P" audit12.py
  "$P" tails.py
  "$P" groups12.py fit
  "$P" groups12.py evaluate
  "$P" initial.py
  "$P" repeats12.py ;;
memory)
  bash windows.sh
  "$P" memory12.py ;;
native)
  : "${E12_APP:?set the signed E12 bundle}"
  if [[ "$E12_APP" != "$T/Protoke.app" ]]; then ditto "$E12_APP" "$T/Protoke.app"; fi
  codesign --verify --deep --strict "$T/Protoke.app"
  "$P" seek.py "$E11_DIR/final/Protoke.app/Contents/MacOS/protokerender" old full text static
  "$P" seek.py "$M/protokerender" packaged full text
  shasum -c "$E11_DIR/preset.sha256"
  E11_DIR="$T" "$P" ../e11/studio.py final "$M/ProtokeMac" export
  E11_DIR="$T" "$P" ../e11/studio.py reopen "$M/ProtokeMac" prepare
  shasum -c "$E11_DIR/preset.sha256"
  "$P" reels.py
  "$P" isolated.py
  "$P" stress.py ;;
review)
  "$P" review12.py
  node check.cjs | tee "$T/browser.log" ;;
tests)
  (cd ../e9 && "$P" -m unittest -v test_e9)
  (cd ../e10 && "$P" -m unittest -v test_graph test_expression)
  cd ../..
  export PYTHONPATH="$PWD:$PWD/scripts" CARGO_TARGET_DIR="$T/target"
  swift test --package-path macos --build-system native --scratch-path "$T/swift" -j 4
  cargo test -j 3 --manifest-path portable/Cargo.toml --locked --offline
  cargo build -j 3 --manifest-path portable/Cargo.toml --locked --offline
  cli="$T/target/debug/protoke-render"
  "$P" scripts/check_native_studio.py --cli "$M/protokerender"
  "$P" scripts/check_portable_rendering.py --cli "$cli" --metal-cli "$M/protokerender" --out "$T/portable" | tee "$T/portable.log"
  "$P" scripts/check_portable_studio.py --author "$T/project"
  "$P" scripts/check_portable_studio.py --cli "$cli" --project "$T/project" --out "$T/moved" --cancel
  "$P" scripts/check_protected_artwork.py "$T/studio-input/Maybe One More.wav" "$T/art-check" --cover "$T/studio-input/Maybe One More.png" --timeline "$T/standard/out.json" --align "$M/protokealign" --renderer "$M/protokerender" --aesthetic lovely --intensity high --creativity high --seed 11 --at 62 --seconds 2 --lyrics-ass "$T/final/14-text.ass"
  env -u PYTHONPATH "$P" scripts/check_release.py ;;
report) "$P" collect12.py ;;
*) echo 'Expected benchmark, memory, native, review, tests or report' >&2; exit 2 ;;
esac
