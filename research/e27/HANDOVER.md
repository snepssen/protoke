# E27 handover

Development branch `codex/protoke-e27`, based on frozen E26 `baseline/protoke-e26` at `c86f311`. E25 remains frozen at `a1528f1`. The user-supplied E26 screenshot, a native comparison frame, an excerpt and verification of all 202 E26 output hashes are retained in the private E27 results.

## Run locally

Open the signed arm64 app. Add a recording or portable project. Use **Look → Composition** or the **Composition** disclosure in **Render Preview** to choose Artwork, Protogen or Hybrid. In Artwork, select Automatic, Cover or Fit. In Hybrid, place the character on the left, right or automatically. In Protogen, select Precision Karaoke or leave Auto Director off for a pure black background. The Face editor retains the existing size, position, glow, dials and preset controls. Choose Matrix, then Curved Matrix for the corrected depth. The shell is an optional presentation switch. The lyric line stepper starts at two on new tracks.

Use the existing **Experimental acoustic pilot** opt-in for qualified E24 sound-group behaviour. Use **Auto** inside Render Preview to change the creative seed at the current position. Project save keeps the chosen composition and active director plan. The native renderer exports the previewed projection. Compatibility uses flat Matrix with static composition.

## Reproduce the local evidence

Set `PROTOKE_RESEARCH_ROOT` to the private research inventory, `PROTOKE_QUALIFIED_PILOT` to the signed previous helper and `PYTHONPATH` to the checkout. The bench reads the existing E23 analysis and E25 visor evidence. Before running it, seed the E27 musical cache from E26's `evidence` folder. E27 writes into its own results directory. Each video job expects an empty destination or a separately archived result folder.

```sh
export PROTOKE_RESEARCH_ROOT="$RESEARCH_VOLUME/Research/Protoke"
export PROTOKE_SWIFT_SCRATCH="$PROTOKE_RESEARCH_ROOT/runs/e27-build"
export PROTOKE_QUALIFIED_PILOT="$E26_CHECKOUT/macos/dist/Protoke.app/Contents/MacOS/protokepilot"
export PYTHONPATH="$PWD"
./macos/build.sh
codesign --verify --deep --strict macos/dist/Protoke.app
python -m unittest discover -s tests
python scripts/check_release.py
swift test --package-path macos --scratch-path "$PROTOKE_SWIFT_SCRATCH" --configuration release
cargo test --manifest-path portable/Cargo.toml --offline
for case in proof geometry clips reading pitch supplement full; do
    python research/e27/bench27.py "$case"
done
python research/e27/studio27.py studio-final
```

The bench uses FFmpeg, system libass, NumPy and Pillow. Use the existing offline Cargo cache when building the wgpu renderer. The tests and proof scripts use private source recordings and presets from the local inventory. The signed build and exports are local artifacts. The app signature is ad hoc for this Mac.

[Composition](COMPOSITION.md) and [visor](VISOR.md) describe the policy and projection. [REPORT.md](REPORT.md) lists the evidence, measured costs and limits.
