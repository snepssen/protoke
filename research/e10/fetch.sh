#!/bin/bash
set -eu
cd "$(dirname "$0")"
for id in NJAT/sing/16 MPOL/sing/11 PMAR/sing/08 SAMF/sing/09 MCUR/sing/10 VKOW/sing/19 ZHIY/sing/14; do
  mkdir -p "$E10_DIR/input/$(dirname "$id")"
  for ext in txt wav; do
    file="$E10_DIR/input/$id.$ext"
    if [ ! -f "$file" ]; then
      curl -fsSL --retry 2 --max-time 100 "https://huggingface.co/datasets/guey-khala-mari/NUS-48E/resolve/4bed1dc4e0dd77808edb3f3be87cb144a5ec3a06/corpus/$id.$ext" -o "$file.part"
      mv "$file.part" "$file"
    fi
  done
done
