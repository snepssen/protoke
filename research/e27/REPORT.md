# E27 Visual Recovery

E27 restores a karaoke-first stage in the signed local Apple silicon build. The prior build is frozen at `baseline/protoke-e26` (`c86f311`). Its 202 output checksums and signed app verified. The private evidence includes the user’s original screenshot, matched E26 and E27 frames, and the original E26 render excerpt.

## 1. The visual regressions

The three-panel composition is removed from the updated modes. Supplied art takes the full intended frame, lyrics sit over the stage in a wide reading area, and the character is optional. The E26 inset and oversized blurred patch are visible in the matched comparison. Existing saved layouts can be opened through the legacy presentation. The updated defaults affect new tracks.

## 2. Artwork as karaoke

*Maybe One More* fills the canvas at 1080p. The original source stays aspect-preserved in Artwork and Hybrid. Face visibility is off in Artwork, including when a track was previously set up with a face. In the actual macOS window, two lines overlaid the lower artwork and the title, credits and small sign remained legible. The restrained and animated tests preserved all 285,465 audited pixels across four unencoded frames, with 169,750–176,772 changed pixels outside that footprint. The crowded Christmas cover controls lighting without relying on parallax. Automatic Fit protects mismatched frames, and Cover remains an explicit choice.

## 3. Reading one or two lines

New tracks use two lines, with one and additional counts selectable. The real *Single File* dense excerpt rendered 44 words in nine seconds at both one and two lines. Short conventional phrases retained their normal reading size and advance display. The typography uses a stable outline and shadow over the scene. The tested mixed script and combining-mark strings retained the original text and time fields. The line budget checks cover one, two and four lines. The *O Come, Save Me* sustained passage shows bounded pitch movement on an existing timed phrase. Turning pitch on changed 65,527 pixels in the selected comparison frame. Off remains available.

## 4. Elongated face and rotation

The frontal LED footprint covers about 49.5% of frame width in the For Posting fixture at the chosen scale. The flat reference and the neutral 1080p face have effectively identical normalised bright-core bounds. Moderate yaw shows both panels with perspective compression on the far side. Extreme diagnostic turns hide the far side more strongly. Front, left, right, pitch up, pitch down and a combined yaw/pitch/roll sweep are retained as native proofs. The first surface calibration and aggressive side-wrap trials exposed undersizing and premature far-eye collapse. The final calibration and reduced wrap corrected those failures in the tested frames.

## 5. Invisible surface

The new geometry participates in visibility at every ray hit. Material opacity defaults to zero. The black-stage video and RGBA frames at 720p through 2160p show individual LED cores and glow. The unlit centre and outer frame are transparent in the visor-only proof. The shell remains optional in the Face editor.

## 6. For Posting and the existing clock

The signed Studio tests verified the original dial payload with the crooked mouth, actual singing, returning to the same packed mouth mask after release, and seeking back to a deterministic quiet pose. The reopened referenced and portable projects reproduced the same sampled frame. The final *Verdict Garbage* excerpt includes real held words, unchanged timings and a native face track. Bucky’s eeps and digital retriggers and Lynn’s fireworks use frozen acoustic performance fixtures. Their motion remains an interpretation of a selected source passage. E24 qualification and the qualified helper digest were preserved.

## 7. Cost and parity

M1 MacBook Pro, native Metal and H.264 hardware encoding. A matched 4-second 1080p sweep used the same mask, pose and resolution, with the old and new projection. GPU command time was **0.198 s for E26 geometry** and **0.234 s for E27 geometry**. Peak renderer RSS was 40.2 MiB in both. The newly prominent LED field does more work per frame. Both runs show zero per-frame visor uploads. The four E27 sweep exports took about 0.98, 1.41, 2.23 and 4.54 s at 720p, 1080p, 1440p and 2160p. No full-size visor coverage buffer is transferred per frame.

The complete *Maybe One More* 1080p60 Artwork export took **83.61 seconds**, with 96.2 MiB peak renderer RSS. It has **14,603 unique presentation timestamps** and zero uneven steps. The audio end precedes the video end by 0.375 ms. GPU time was 13.32 s and encoder submission was 56.24 s. The E26 reference took 74.95 s for a different composition with a smaller lyric area and a curved visor. The E27 artwork release proof has no character and ran alongside local verification. These full exports are not an isolated comparison of visor speed.

The signed Studio test kept all copied media hashes and published word times stable. It switched stage and Matrix types, regenerated in about 1.6 ms, reopened both project types, cancelled and restarted native export, and exported through FFmpeg Compatibility. The actual native preview and encoded export differed by 3.87 mean absolute RGB levels on the sampled 0–255 frame. The flat wgpu 1080p artwork-and-type sample matched Metal RGB exactly. The live macOS run verified 0.5× and 1× playback, pause, resume, seeking, replay from the end, one-line selection, and switching stages at the current clock. Settled 996 × 560 normal-speed windows drew 120–121 unique frames in about two seconds. Display latency was not measured.

## 8. Remaining visual work

Hybrid placement uses text and saliency geometry. The character is easiest to read over quiet areas. Dense art such as *Maybe One More* can still compete with the LED face, even when both fit. An artwork-specific manual position or a simpler Artwork composition remains appropriate for those inputs. The measured normal turn and transparent stage are ready for use on Metal. Curved wgpu, physical Windows/Linux testing, and a broader multilingual typography and reframing evaluation remain open. The E27 approach uses creative profiles and readable layouts for both restrained and electronic treatments. It does not infer a song’s genre.

## Qualification

Python ran 314 tests with one skip and zero failures. Swift passed 31 and the portable Rust test passed. The full release audit continues to report the same 22 private-path findings as the frozen E26 branch. E27 adds no publication-audit findings. The bundle signature and the E24 helper digest verify locally. This is a private development build.

The local results contain `proof/composition-comparison.png`, `visuals/visor-comparison.png`, `visuals/neutral-1080.png`, `reading/release-comparison.png`, the complete export in `full`, representative clips in `proof`, `clips`, `reading`, `pitch` and `supplement`, and the aggregated `benchmarks.json`. [Handover](HANDOVER.md), [composition policy](COMPOSITION.md) and [visor geometry](VISOR.md) give the controls and reproducible commands.
