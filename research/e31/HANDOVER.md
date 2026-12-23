# E31 handover

Branch `claude/protoke-e30` (E31 continues on it). Local only, nothing pushed.
`$R` is the research runs folder on the SSD; `$PY` is the app's Python.

## Commands

    "$PY" scripts/director_oracle.py --out $R/e31/director-oracle --research $R
    "$PY" scripts/composition_oracle.py --plans $R/e31/director-oracle --out $R/e31/composition-oracle
    PROTOKE_PROJECT_ORACLE=$R/e29/project-oracle/oracle.json PROTOKE_DIRECTOR_ORACLE=$R/e31/director-oracle \
      PROTOKE_COMPOSITION_ORACLE=$R/e31/composition-oracle swift test --package-path macos --scratch-path $R/e29-build
    "$PY" scripts/check_release.py    # also runs the Python tests; the 22 private-path findings are known

Record both oracles again after any deliberate change to `director.py`; the
Swift port must change with it. Rebuild the app after Python changes, because
the bundle holds a copy of the backend.

## Things to know
- `PyValue` accepts `nil` as Python's `None`, which is a value. To say "absent"
  in an optional, write `Optional<PyValue>.none`.
- Leave `PROTOKE_DIRECTOR_CLI` unset to use the Python planner and compiler.
- Next: E32 face motion, then E29 increment 2 (native project save).
