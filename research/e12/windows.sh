#!/bin/bash
set -euo pipefail
U="$PROTOKE_RESEARCH_ROOT/runs/e11"
T="$E12_DIR"
for m in low standard; do
  mkdir -p "$T/$m"
  if [[ ! -e "$T/$m/out.json" ]]; then
    /usr/bin/time -l "$U/final/Protoke.app/Contents/MacOS/protokealign" perform --memory "$m" --audio "$U/studio-input/Maybe One More.wav" --stem "$U/studio-input/Maybe One More_(Vocals).wav" --transcript "$U/raw.json" --lyrics "$U/reference.txt" --model-dir "$PROTOKE_RESEARCH_ROOT/cache/models/music-lyrics/5a75dac46091289a9040ac88fca5cf288ea85699" --cache "$T/$m" --output "$T/$m/out.json" 2>"$T/$m/cost"
  fi
done
