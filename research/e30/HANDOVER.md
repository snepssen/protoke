# E30 handover

The plan is in `research/ROADMAP.md` and the issues in `research/BACKLOG.md`. The build and test commands are in `research/e29/HANDOVER.md` and are unchanged.

## Measure look-edit latency

```sh
R=/path/to/Research/Protoke/runs   # the runs folder on the development SSD
B=macos/dist/Protoke.app/Contents/MacOS
M="$R/e30/inputs/mom/Maybe One More"     # a copy; preparing writes sidecars beside it
PATH=/opt/homebrew/bin:$PATH PROTOKE_RENDER_CLI=$B/protokerender PROTOKE_PHONETIC_CLI=$B/protokealign \
  PROTOKE_E23_CLI=$B/protokepilot "$HOME/Library/Application Support/protoke/python/bin/python" \
  scripts/profile_look_edit.py --audio "$M.wav" --cover "$M.png" --lyrics "$M.md" \
  --out $R/e30/profile-after --face --curved --repeat 1
```

- `--edits font,colour` sends a subset of the edits.
- `--start '{"lineCount":1}'` prepares with those settings, which is how you compare against a fresh build.
- Each row records the SHA-256 of every asset the preview hands to the renderer.

## Rules

- **Before** adding a setting the face reads, check `LYRIC_ONLY_KEYS` and `face_visor.HEADER_KEYS`. A key in either list must never affect the face's motion: `tests/test_face_identity.py` enforces this. Add any new lyric-only or header-only key to its `CHANGED` list or header cases.
- `compile_track` must stay `compile_motion` followed by `header`. The key order is part of the byte format.
