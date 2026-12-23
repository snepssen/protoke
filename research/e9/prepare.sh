#!/bin/bash
set -eu
cd "$(dirname "$0")"
R=${PROTOKE_RESEARCH_ROOT:?set the research root}
D=${E9_DIR:-$R/runs/e9}
mkdir -p "$D/takes"
for id in ADIZ/sing/01 JLEE/sing/05 KENN/sing/04 MPUR/sing/02 JTAN/sing/07 JTAN/read/07 MPUR/read/02; do
  mkdir -p "$D/input/$(dirname "$id")"
  for ext in txt wav; do
    file="$D/input/$id.$ext"
    if [ ! -f "$file" ]; then
      curl -fsSL --retry 2 "https://huggingface.co/datasets/guey-khala-mari/NUS-48E/resolve/4bed1dc4e0dd77808edb3f3be87cb144a5ec3a06/corpus/$id.$ext" -o "$file.part"
      mv "$file.part" "$file"
    fi
  done
done
manifest=$PWD/inputs.sha256
(cd "$R" && shasum -a 256 -c "$manifest")
if [ ! -f "$D/takes/probe.json" ]; then
  "$R/derived/e6-fixtures/bin/e6-takes" takes.json "$D/takes"
fi
espeak-ng -v pl -s 210 -w "$D/takes/polish.wav" 'Szybkie żaby skaczą przez rzekę'
espeak-ng -v es -s 190 -w "$D/takes/spanish.wav" 'La lluvia cae noche tras noche'
