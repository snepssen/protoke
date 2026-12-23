# E33 handover

Branch `claude/protoke-e30`. Outputs are in `$R/e33`, where `R` is the runs
folder of the Protoke research directory.

    LIB=$R/e33/runtime/libonnxruntime.1.24.2.dylib
    macos/onnxruntime-library.sh ONNXRUNTIME.xcframework "$LIB"     # voice-core's .build/artifacts has it

Compare native recognition with `onnx-asr` (about 40 s per four-minute song, run
one at a time because each process holds the model):

    python scripts/recognition_oracle.py --tool $R/e29-build/release/protoke --library "$LIB" --out $R/e33/recognition SONG...

Build the app with recognition bundled:

    PROTOKE_ONNX_LIBRARY="$LIB" PROTOKE_SWIFT_SCRATCH=$R/e29-build PROTOKE_QUALIFIED_PILOT=$R/e28/qualified/protokepilot ./macos/build.sh

Without `PROTOKE_ONNX_LIBRARY` the app still builds and uses Python.

- Any ONNX Runtime from 1.24 opens. Bundle 1.24.2: the music model's timing changes on others.
- Speech recognition was checked on 1.24.2 and 1.32.0, with the same words.
- `$R/e33/music` has the E12 comparison, `$R/e33/reopen` the saved-project check and `$R/e33/timeline` the native/Python check.
- The features follow onnx-asr's NumPy frontend, which it uses on the CPU, not
  its ONNX graph.
- Compare again after changing `NemoFeatures`, `SongParts`, `Words` or
  `Parakeet`, or after moving the runtime or model version.

Compare native decoding with FFmpeg (seconds per song):

    python scripts/decode_oracle.py --tool $R/e29-build/release/protoke --out OUT.json AUDIO...

- `performance_timing.TIMELINE` is part of the cache key. Raise it when the way words become the timeline changes.
- `$R/e33/decode` has the decoding comparison and `$R/e33/phoneme` the phoneme runs.

## Acoustic reconciliation

Check the packaged app after any change to the build, packaging, runtime or
models (about 40 s with the seven-second fixture, installed models needed):

    F="$R/e23/studio-fixture"
    python scripts/packaged_health.py macos/dist/Protoke.app "$F/Pilot performance.wav" "$F/Pilot performance (Vocals).wav" --work $R/e33/acoustic --output OUT.json

- Add `--track FILE` and run the Swift tests with `PROTOKE_TRACK_JSON=FILE` to check that the Mac app can read what the service sends.
- `scripts/timing_reconciliation.py` (15 s, `PROTOKE_RESEARCH` set) scores E12 and E13 on today's words.
- `scripts/pilot_controls.py` repeats the E24 independence control.
- `$R/e33/requalify` has the E24 archive, fresh, control, full-song and Studio results. For the
  full song, pass the registered lead stem with `--voice`; without it the lane is the mix and nothing matches.
- `research/e24/studio24.py` checks the four display modes on the built app. Its output folder must be new.
- `TIMELINE` is 3. `project(..., version=2)` reproduces the earlier words, so old corrections still match.

Next: see `research/ROADMAP.md`. Read `research/ACOUSTIC_CAPABILITY_LEDGER.md` before moving
any acoustic stage, and update it afterwards.
