# Protoke portable rendering

## Architecture decision

Use Rust wgpu and WGSL for an offscreen Windows and Linux compositor. Keep Swift Metal and its IOSurface/VideoToolbox path on macOS. Pin the eighth-pass input and output at `2feafbc` before changing the implementation.

| Boundary | Today | Ninth-pass shared or platform-specific interface |
| --- | --- | --- |
| Source, lyrics, scores and stems | Python prepares the queue and owns the word clock and saved timing | Existing preparation and content identities |
| Features, events and modulation curves | NumPy/Python caches source evidence and produces timed controls | Composition v1 is the downstream input without a DSP dependency |
| Scene, time and effects | JSON recipe and Swift evaluation | Same v1 document and published effect rules, with independent Swift and Rust conformance tests |
| Text, equaliser and visor | Existing ASS generators, libass creates coverage | Reuse the C libass adapter and labelled ASS inputs, with host font providers |
| GPU | Metal owns the artwork, atlas, transforms and preview target | wgpu adds an offscreen target, textures and instanced WGSL quads |
| Preview | SwiftUI presents Metal against AVPlayer time | Keep this path. Portable offscreen rendering can feed existing preview players while frontend surface integration is developed |
| Video encoding | VideoToolbox/AVAssetWriter on macOS and FFmpeg Compatibility | Raw bounded frame transport for portable encoding, with the encoder selected independently |
| Audio and publishing | FFmpeg decodes and muxes, Python stages and publishes | Keep source audio, cancellation and staging semantics |

wgpu supplies DX12 and Vulkan through a common native API and handles shader translation from WGSL. The Linux Vulkan path can be run on Mesa software Vulkan in CI. The CLI has no browser dependency and separates device initialisation from file preparation. The portable renderer adds a pinned Rust build dependency and a runtime system library requirement for libass. [wgpu backends and build features](https://wgpu.rs/doc/wgpu/documentation/features/index.html)

Dawn offers similar backend coverage and WGSL with a C API. A C++ runtime, build and packaging integration would add work here. Direct Vulkan gives more control of queues, surfaces, allocation and encoder interop. It also brings explicit synchronisation and descriptor maintenance. Direct3D makes Windows video surface work easier to explore while requiring a separate Linux compositor. The existing Metal engine remains the direct native route to VideoToolbox. [Dawn](https://dawn.googlesource.com/dawn) · [Vulkan documentation](https://docs.vulkan.org/) · [Direct3D 12](https://learn.microsoft.com/en-us/windows/win32/direct3d12/direct3d-12-graphics)

Initial work implements a capability/device probe, v1 validation and conformance, bounded offscreen output, and a pipe adapter for FFmpeg. Direct Media Foundation, VA-API and NVENC surface paths require device-specific measurements. The optional FFmpeg hardware adapters negotiate an encoder separately from the compositor. Their frame source still involves GPU readback. [FFmpeg encoder reference](https://ffmpeg.org/ffmpeg-codecs.html)

## Migration boundaries

Move the preparation and information APIs to an eventual native service incrementally. Content hashing, media probing, cache indexing and job lifecycles have stable interfaces and are good first candidates. DSP, separation and speech inference have runtime and model dependencies that require separate acceptance. The ASS authoring inputs and route compiler can be migrated after same-recipe conformance can detect drift. FFmpeg remains responsible for decode, mux and Compatibility. Its future replacement can be evaluated by operation.

## Renderer contract v1

The application negotiates a device and then opens a portable recipe. The offscreen tool exposes `--list-devices` and `--probe-json`. Reports distinguish device initialisation, ASS coverage, offscreen and interactive presentation, live patches, software adapters, frame transport and direct encoding. File-safe settings stay on the original project timeline. DX12 and Vulkan adapters have session-local numeric IDs. Set `PROTOKE_GPU_ADAPTER` to an ID from the device list. The service uses a fresh process for each export or rendered proof. Device loss and malformed assets produce an error, and Automatic can select Compatibility for a representable look. A musical look receives the specific error when Compatibility would drop part of it.

The compositor accepts a prepared path for PNG/JPEG artwork and ASS coverage tracks. Project-relative paths resolve from the recipe directory. Prepared temporary recipes may also use absolute paths. Only ordered image, visor, text, waveform, solid and particle layers are implemented. Blending is ordinary source alpha. Video, custom blend and mask fields yield explicit capability errors. Preserve the existing FFmpeg path for frame warps, VHS, Shuffle that selects those warps, and Extreme Strobe. Video/mask layers will require timed source decoding, resource lifetime and compositing semantics before they can become portable.

For the desktop app the frame consumer reads BGRA from a pipe with backpressure. A portable renderer keeps one readback buffer and one target, waits for completion before reusing them and bounds artwork/atlas allocation to 256 MiB and drawing to 16,384 instances per frame. The service starts and stops the compositor and encoder together and publishes only a completed staged output. An FFmpeg hardware encoder is used after a real trial, with a software retry if the full input fails. Native Metal export retains its direct IOSurface path and can retry the same Metal composition with FFmpeg software H.264. The raw pipe has an application-level readback even with a hardware encoder downstream.

## Effect behaviour

- Clock units are integer microseconds. At zero-based frame `n`, time is the floor of `n × 1,000,000 × denominator / numerator`. Render while time is below duration. ASS uses floor milliseconds. The source audio plays independently from this clock and the export mux uses the selected master. The frame reader may request an explicit time and tests evaluate frames out of order.
- Continuous values interpolate linearly and hold endpoints. Resolve the default, constant or keyed value first. Apply routes in document order. The compiler puts priority order into that list. Apply Add as `x + sample × amount`, Multiply as `x × (1 + sample × amount)`, and Min, Max and Replace against `sample × amount`. For automated routes blend the result from the prior value by intensity, capped at 1.5. Clamp the final parameter to its named bounds. Source offsets and anticipation have already been applied when Python compiles the curves.
- Coordinates start at the upper-left. Position and rectangles are fractions of the composition. Scale is relative to each rectangle centre. Rotate in aspect-correct coordinates, around its centre, in radians. A visor/text transform first positions its constituent masks around the layer centre. Artwork centre-crops using the input and destination aspect ratios. Samples clamp to the texture edge and use bilinear filtering. Native shader parameters use Float32. Normalized BGRA8 is the encoded colour representation. Blending happens in the numeric texture space before FFmpeg colour conversion.
- Distortion displaces image UVs with deterministic sines at evaluation time. Blur weights the centre and four axis neighbours. Grade order is sample/tint, saturation, hue, contrast, then exposure. Light and vignette operate relative to the output frame. The texture atlas supplies linear alpha coverage for text, equaliser and visor. Their resolved colour and glow are applied after sampling.
- Ambient drift uses the same fixed sinusoids for zoom, axes and exposure. Particle positions derive independently from time and seed. The 32-bit LCG uses multiplier 1664525 and increment 1013904223. Its four draws per particle set x, y, size and speed. Use the fractional part of the y trajectory. Emission is capped at 96 particles per layer. Different frame rates and seeking evaluate the same state at overlapping times.

| Parameters | Default | Range |
| --- | ---: | --- |
| x, y | 0 | –0.5 to 0.5 of the frame |
| scale | 1 | 0.1 to 4 |
| rotation | 0 | –3.15 to 3.15 radians |
| opacity | 1 | 0 to 1 |
| vignette, light | 0 | 0 to 1 |
| glow | 0 | 0 to 2 |
| emission | 1 | 0 to 2 |
| distortion | 0 | –6 to 6 |
| blur | 0 | 0 to 12 input texels |
| exposure | 0 | –0.65 to 0.65 stops |
| contrast, saturation | 0 | –0.85 to 1.5 relative to neutral |
| hue | 0 | –6.3 to 6.3 radians |
| fall | legacy rising behavior when absent | –2 to 2 when present |

## Typography and project folders

The same ASS positioning, coverage order and activation rules apply on the three systems. Exact line breaking in a controlled pair requires the same fonts and layout inputs. Host font selection, fallback and rasterisation can vary with platform and libass build. The fixture has English, Polish, Hungarian, decomposed accents and mixed Hebrew/Greek. It tests lyric cue activation separately from raster appearance. Compare fixed fixtures with `PROTOKE_RENDER_FONT` pointing to the same redistributable family on each system. User fonts remain local to each system.

Move the master, its artwork and lyric sheets, the content-bound `.visual.json` and `.stems.json`, recognised words and manual timing sidecars in the same folder structure. Relative stem paths and content identities survive a move. Machine caches and decoder/model installations are separate. A destination can rebuild missing evidence while keeping positions, words and route definitions. Files referenced by path outside the folder, installed fonts and platform-local Stats presets require separate transfer or selection. The acceptance fixture exercises a renamed directory, Unicode names, artwork, supplied stem offsets, manually timed and intentionally untimed words, live-route persistence and fresh preview/export.

## Platform validation

Windows and Linux expose renderer choice, source mode, analysis quality, musical preset, overall intensity and lyric-free preparation in Look → Music. Edit Modulation in Sync adjusts the selected route’s strength and enabled state, plus overall intensity. It updates the next rendered proof and export. Save with Song persists those settings. On Windows and Linux, Render Preview plays a short proof rendered at the selected point on the source timeline. Interactive GPU presentation, same-player patching and measured input-to-display latency are future work on those systems. The Mac retains its direct live preview.

For a physical Windows or Linux host, install the matching packaged app, FFmpeg and libass. On Windows install a compatible UCRT x64 libass package and set `PROTOKE_LIBASS` to its absolute DLL path, with the dependent DLLs beside it. On Linux install `libass.so.9`, Vulkan loader and the driver's Vulkan ICD. Start the app from the matching launcher. The host needs Python and NumPy for musical evidence and a local separator or supplied stems. Package launch has no Cargo requirement.

1. Run `App/protoke-render --list-devices` (use `.exe` on Windows). Confirm integrated and discrete adapter selection where available. Leave `PROTOKE_GPU_SOFTWARE` unset for physical device acceptance.
2. Run `python scripts/check_portable_rendering.py --cli <renderer> --out <scratch>` from a source checkout with the same system libraries and font. Check driver identity in the output.
3. Launch the packaged frontend, import the authored fixture with stems, and prepare through Sync. Play the proof, move the cursor, change a route, save it and render again. Check preset, intensity, route, word clock and the untimed word on reopening.
4. Export 1080p60, cancel an export, and restart. Inspect the render log for the actual encoder. Run once with Compatibility on a legacy frame warp and confirm the effect still appears. Inspect decoded duration and frame count with FFprobe.
5. Repeat with live recordings and a long song, varying compositor adapter, Wayland/X11 where relevant, and target resolutions. Capture the precise GPU, driver, renderer, encoder and timings. Keep physical-GPU and software results separate.

Hosted CI builds the portable contract on Windows and Linux and uses Mesa software Vulkan on Linux. The optional Physical GPU workflow uses explicit `protoke-gpu` self-hosted labels. It expects provisioned Rust 1.91.1, Python and libass. Windows hardware encode and Linux hardware encode require real device, driver and codec acceptance even when the offscreen path passes.
