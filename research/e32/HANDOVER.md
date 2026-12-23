# E32 handover

Branch `claude/protoke-e30` (E32 continues on it). Local only, nothing pushed.
`$R` is the research runs folder on the SSD; `$PY` is the app's Python.

    "$PY" scripts/character_oracle.py --out $R/e32/mask-oracle --jobs 6 --pilot $R/e24 --captured $R/e32/capture
    PROTOKE_CHARACTER_ORACLE=$R/e32/mask-oracle swift test --package-path macos --scratch-path $R/e29-build \
      --filter ProtokeCharacterTests

The other oracle variables and the audit command are in `research/e31/HANDOVER.md`.
Record the oracle again after any deliberate change to `face_performance`,
`face_visemes`, `face_expression`, `face_render.face_motion` or its outlines,
`face_matrix` or `face_visor.compile_motion`; the Swift port must change with it.
Use `power(x, y)` for Python's `x ** y`, never `pow`. `captured-*.request.json` files in the oracle folder are
real-song requests: keep them.

`PROTOKE_DIRECTOR_CLI` names the one `protoke` tool, for the director and the
character. Leave it unset to use Python for both.
