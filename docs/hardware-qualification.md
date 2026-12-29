# Desktop hardware qualification

Use a local build and a synthetic or shareable fixture. Record the app version and platform using **Diagnostics**, then save the local bundle and the results below. Physical results distinguish the compositor, the presentation path and the encoder.

## Configurations to check

| Platform | Graphics | Presentation and encoder |
| --- | --- | --- |
| Windows x64 | DX12 and Vulkan on Intel, AMD and NVIDIA, including an integrated/discrete pair | WPF readback; H.264 and HEVC Media Foundation or NVENC when a trial produces a valid file |
| Linux x64 and ARM64 | Vulkan on Intel, AMD and NVIDIA where applicable, plus Mesa software Vulkan as a control | GTK under both Wayland and X11; VA-API and NVENC where available |
| macOS ARM64 | Apple GPU and native Metal | SwiftUI direct Metal surface and direct VideoToolbox export |

Use `protoke-render --list-devices` to enumerate adapters. Configure `PROTOKE_GPU_ADAPTER` with the adapter number, then restart Protoke. On an isolated software Vulkan run set `PROTOKE_GPU_SOFTWARE=1`. Record the backend and software status reported by the running app. A driver or encoder listed by the system still needs execution on that configuration.

## Procedure

1. Unpack the supplied archive. Install the external runtimes in the package guide. Launch the supplied launcher, open Diagnostics and record adapter, driver, playback presentation, renderer and current encoder trials.
2. Run **Built-in Checks** and save the local report. Repeat with the hardware renderer selected explicitly. Keep a note of each unavailable stage.
3. Add a portable project folder in the app, prepare it and compare timings, an intentionally untimed word, lead and backing stem identities, offsets, visor and modulation settings. Reopen after renaming or moving its parent directory.
4. Open **Live Preview** in Sync on the portable apps, or **Render Preview** on macOS. Seek both directions, scrub rapidly, play at 0.5× and 1×, pause, resize and adjust intensity while playing. Apply a drum scale, bass distortion and vocal visor route. Save with the song and reopen it. Record preview transport, render latency and skipped frames shown by that app. Record visible clock drift if present.
5. Export a short project at 1080p60. Check playback, frame count and audio/video end alignment. Repeat at portrait 1080p60, 1440p60, 4K30 and 4K60 where available. Hardware success requires a completed, decodable file on the selected encoder.
6. On the portable renderer repeat a visor-heavy file using `PROTOKE_VISOR_COVERAGE=tiles` and the default atlas. Run the exact-pixel conformance check below before comparing elapsed times. If graphics or the encoder fails, record the error identifier and try reopening the preview or retrying with software encoding. Confirm that work remains in place after cancellation and that a fresh export succeeds.
7. Select a frame motion, VHS or Extreme Strobe configuration as appropriate to the test environment. Confirm that the live preview shows it and that the export log names the native renderer. Check that the ordinary editing workflow stays available when graphics initialisation fails.
8. Save another report after the tests. Include OS version, window protocol, driver, graphics backend, resolution, frame rate, preview transport, encoder trial and full-file outcome. Review reports locally before sharing.

## Reproducible checks

```sh
python scripts/check_portable_rendering.py --cli /path/to/protoke-render --out ./render-results
python scripts/check_production_rendering.py --cli /path/to/protoke-render --out ./production-results
python scripts/check_portable_studio.py --author ./fixture
python scripts/check_portable_studio.py --cli /path/to/protoke-render --project ./fixture --out ./studio-results --cancel
```

Add `--allow-software` to the composition checks for Mesa software Vulkan. The local GTK automation build can compile with `-Xswiftc -DPROTOKE_FRONTEND_CHECK` and drive the packaged launcher as `Run-Protoke.sh --frontend-check RESULT.json MASTER.wav` under Xvfb. Use the generated fixture and separate per-run data and cache directories.
