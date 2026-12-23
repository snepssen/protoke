# E26 handover

Development branch `codex/protoke-e26`. Frozen E25 reference `baseline/protoke-e25` at `a1528f1`. Its signed local app and 72 output checksums were verified before development. E24 retains its existing research qualification and the bit-identical helper in the signed E26 app.

## Open in Studio

1. Open the signed local `Protoke.app`. Add a recording or a portable project. Supplied artwork and timed lyrics are optional.
2. In **Look → Motion & Light**, enable **Direct the video automatically**. Start with **Gentle Motion**, **Cinematic** or **Precision Karaoke**. Intensity, Creativity and Aesthetic can each be changed.
3. Prepare the recording, choose **Render Preview**, then play or seek on the master clock. **Auto** changes the director seed. Use **Direction controls** in Look to keep palette, layout or character direction when regenerating. **Experimental acoustic pilot** in Files remains a separate opt-in.
4. Save a Portable Project to retain the plan and active controls. Choose Native for E26 export. Classic projects continue to support FFmpeg Compatibility.

For the existing For Posting face, enable Face on the song and select the saved design, Matrix and Curved Matrix. The Preview displays the curved visor with the original crooked rest. For user-authored protection, place `ArtworkName.protect.png` next to the cover. Use the same dimensions and mark protected pixels in white.

## Reproduce

From the E26 checkout, set the environment variables to the local research archive, E25 qualified helper and existing Python toolchain. The runner reads the frozen source, lyrics and analysis inventories already in the private research archive. Its result folders are single-run destinations. Archive an existing result folder before repeating if its output must be retained.

```sh
export PROTOKE_RESEARCH_ROOT="$RESEARCH_VOLUME/Research/Protoke"
export PROTOKE_SWIFT_SCRATCH="$PROTOKE_RESEARCH_ROOT/runs/e26-build"
export PROTOKE_QUALIFIED_PILOT="$E25_CHECKOUT/macos/dist/Protoke.app/Contents/MacOS/protokepilot"
export PYTHONPATH="$PWD"
./macos/build.sh
codesign --verify --deep --strict macos/dist/Protoke.app
python -m unittest discover -s tests
python scripts/check_release.py
swift test --package-path macos --scratch-path "$PROTOKE_SWIFT_SCRATCH" --configuration release
cargo test --manifest-path portable/Cargo.toml --offline
for case in art quality controls transitions clips full; do
    python research/e26/bench26.py "$case"
done
python research/e26/studio26.py studio-final
python research/e26/bench26.py repeat
python research/e26/verify26.py gallery
```

For the flat wgpu spot checks, set `PROTOKE_WGPU` to the installed or locally built portable renderer. The native preview metrics file is optional and receives width, height, elapsed seconds, unique frames, draw count, accumulated draw submission seconds and accumulated GPU seconds. Pre-create it before launching the app with `PROTOKE_PREVIEW_METRICS_FILE`. The built-in export helper emits its own Metal metrics via `--metrics`.

```sh
cd "$PROTOKE_RESEARCH_ROOT/runs/e26"
mkdir -p portable
"$PROTOKE_WGPU" artwork-proof/depth.json --output - --start-frame 170 --frames 1 \
  --metrics portable/wgpu-artwork.json > portable/wgpu-artwork.bgra
"$PROTOKE_WGPU" quality/original-2160.json --output - --start-frame 260 --frames 1 \
  --metrics portable/wgpu-flat-type.json > portable/wgpu-flat-type.bgra
cd "$E26_CHECKOUT"
python research/e26/verify26.py checks
python research/e26/verify26.py manifests
```

The packaged proof contains the build, audit, Swift and Rust logs under the names expected by the manifest script. The summary script reads the recorded preview metrics if present.

The private results include `benchmarks.json`, `inputs.sha256`, `outputs.sha256`, `Protoke-E26-arm64.zip` and the complete 1080p60 export. From the results folder, run `shasum -a 256 -c inputs.sha256` and `shasum -a 256 -c outputs.sha256`. The input manifest identifies local original files and frozen evidence. Keep it with the local run. See [REPORT.md](REPORT.md) for precise coverage and remaining work.
