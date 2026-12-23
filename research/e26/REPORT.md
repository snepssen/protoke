# E26 Intelligent Auto Director

E26 is available as an opt-in, locally signed Apple silicon Studio build. It prepares a persistent song plan, compiles the plan for live playback and native export, and lets the user adjust or regenerate the treatment without repeating recognition. E25 was frozen at `a1528f1`. Its signed app and all 72 recorded output hashes verified. The E26 build retains the exact E24 qualified helper.

## 1. Coherence across a performance

*Maybe One More* runs as an 18-scene performance with separated artwork, character and reading regions. It includes a restrained introduction, one build, four drops, four breakdowns and other flow, peak and quiet scenes. The build-to-drop excerpt at 195–208 s changes the camera role, palette and motif around the inferred 201.48 s boundary. The last quiet passage holds the visual language more steadily. Precision Karaoke keeps the main treatment plain and the timed lyrics easy to find. Electronic and Party Hard use the same structure with stronger effects. The rendered examples demonstrate coordinated decisions on the tested songs. A broader A/B preference study remains open.

## 2. Independence of the creative controls

With inputs and seed held fixed, intensity scales bounded camera travel and accents while retaining the motif selection and layout. Creativity changes which motifs, variations and layout choices are eligible. Aesthetic changes the palette, visual vocabulary and movement character. Raising creativity with low intensity yields more visual ideas with restrained movement. Common scene and comfort constraints still apply. The test set contains same-seed, changed-seed, one-axis and lock comparisons. Regeneration kept the published word clock and completed on reused evidence.

## 3. Artwork participation

Vision found two foreground instances and 23 text polygons on the 1,672 × 941 Christmas artwork. The source and restoration mask shared their aspect-contained transform. Five matched unencoded 720p frames had zero changed pixels inside a 103,114-pixel audit footprint covering detected geometry, the script title and the small sign. The deliberate unprotected displacement and blur control changed 102,358 pixels in that footprint. Across the five samples, 102,309–108,836 pixels changed outside it. Here the variation came from local lighting. The full cover offered too little confidently movable background for depth motion.

A separately authored fixture with a gradient, foreground silhouette, three isolated lettering areas and an optional correction mask verifies depth translation. Its 1440p and 2160p pairs each preserved every tested foreground and text pixel across three frames, with up to 462,263 and 1,040,621 changed background pixels respectively. The safe patch moves over the original pixels. The real Christmas cover is also included in UHD and portrait samples. OCR and foreground confidence vary by image. Faceless or complex illustrations can fall back to a stationary plate, conservative bands and optional hand-drawn protection.

## 4. Pitch, rhythm and reading

Lyrics use the existing Word, Syllable and Adaptive timing paths. When enabled, lead pitch changes the vertical position of a stable text group. The equivalent route is zero for Off, Reduced Motion and rapid reading. The long-vowel sample binds a real *Verdict Garbage* acoustic passage to one authored demonstration caption. Its compiled pitch signal has 31 points and ranges from −0.4314 to 0.1065. The caption and its times belong only to the fixture. The app preserves lyric timing and wording. The production-style fixture supplied fresh E24-qualified lead evidence. The research renders also replay frozen E23 evidence as indicated in the preflight data. They do not expand E24 qualification.

The available lead signals for Lynn’s fireworks and Bucky’s eeps and digital chops drove an abstract visual accent with no invented lyric. The three compiled envelopes peaked at 0.3064, 0.3743 and 0.5980 respectively. These are rendering examples from preselected passages. They do not estimate the accuracy of recognising those sounds.

## 5. Character coordination

The full-song render uses the E25 Curved Matrix performer and a frozen For Posting geometry fixture. The signed Studio regression verifies equality of the original dial payload, shared word clocks with the director off and on, protected projection, the same reopened preview frame, and seek determinism. The macOS window played the reopened project with the curved visor, its crooked resting expression, the artwork and timed highlights. Scene direction controls the character’s placement, available movement, light and gaze. Its mouth samples stay on the E25 performance clock. The flat and native curved subjects were both exercised. The classic FFmpeg path exported the fixture successfully.

## 6. Musical transitions and limits

The structure inventory contains eight recordings and 11–29 inferred sections per recording. It records local tempo, novelty, rhythmic confidence, recurring labels and the aligned stem roles available on each input. A section change can affect several layers coherently without independent routing by the user. *Single File* demonstrates a texture transition at about 210.12 s and a separate gently treated ending. The last wide analysed section retains a peak tag and fails to isolate the ambient tail. Its conservative visual profile is a useful fallback. There is no validated recall for through-composed boundaries or genre changes. *O Come, Save Me* and *The Courtesy Forecast* show choir and chant treatments. *Karubi Birthday* provides the Party Hard example from an existing cached recording. The second birthday track and semantic interpretation of genre or lyrics were not qualified.

## 7. Runtime and resource cost

M1 MacBook Pro, Apple silicon, VideoToolbox hardware H.264. The frozen E25 and E26 runs share the same 243.37 s master, 1080p60 output and encoder target. E26 adds different artwork, surround, lettering protection and layout. The comparison measures the delivered compositions rather than an isolated renderer speedup.

| Measurement | E26 | E25 reference |
|---|---:|---:|
| Full native render and encode, isolated repeat | 74.95 s | 76.13 s |
| Full initial E26 final render with concurrent verification | 98.13 s | |
| Render loop / encoder submission, isolated repeat | 36.60 s / 35.95 s | 33.16 s / 41.04 s |
| GPU compositor time, isolated repeat | 18.05 s | 15.05 s |
| Peak renderer RSS, isolated repeat | 80.2 MiB | 78.9 MiB |
| Asset and atlas residency | 19.1 MB | 10.2 MB |
| Total layer uploads / maximum frame upload | 55.3 MB / 201 kB | 111.9 MB / 378 kB |
| Per-frame visor uploads | 0 bytes | 0 bytes |
| Measured video bitrate | 11.85 Mb/s | 3.65 Mb/s |

Both final E26 exports have 14,603 unique presentation timestamps with uniform frame steps. The first completed final export’s audio end is 0.375 ms before the video end. Encoded frame count and audio end match the declared master-clock duration within one frame. The visual treatment increases output size compared with the E25 reference.

Cold structure computation across seven uncached library inputs took 0.18–0.34 s after 0.52–2.36 s of stem feature preparation. Warm structure lookup took about 4–10 ms. Whole artwork analysis, including text geometry, took 4.64 s on the successful cold run. The first timeout is retained as a fallback example. The phase-by-phase Vision cost was not independently measured. The 11.4 kB full-song plan took 98 ms including director inputs. Warm seed planning took 11 ms. Recipe compilation took 1.56 s, and the separate full character track compilation took 6.39 s.

On the signed 7-second Studio fixture, cold recipe preparation took 1.47 s, warm preparation 13 ms, regeneration 5 ms, and the changed recipe with character 0.64 s during the final verification run. The native window showed 114, 121 and 121 unique 1056 × 594 frames in three roughly 2-second playback windows, with 0.44–0.57 ms per frame of reported GPU time. The first window includes settling. Display presentation latency, steady-state utilisation and system-wide memory were not instrumented. The app process was sampled at about 101 MiB RSS after playback. The 1440p and 2160p 4-second fixture exports produced 240 frames in 2.39 s and 4.63 s respectively.

## 8. Parity, regressions and open platform coverage

The signed Studio smoke test cancelled then restarted an actual native export. It checked the unchanged recording, vocals, original artwork and word file hashes. The 30 and 60 fps preview-to-encoded export comparison yielded 2.20–2.69 mean absolute RGB error on a 0–255 scale across six sampled frames. The separately exported Studio job matched at 2.47. Both saved-project modes reopened on an identical sampled frame. The flat wgpu path on the M1 Metal adapter matched native RGB exactly on the sampled 720p protected-art and 2160p lyric frames. A curved wgpu implementation and physical Windows and Linux execution remain open.

Python ran 308 tests with one skip and zero failures. Swift passed 31 and Rust passed its offline unit test. The complete release audit still reports the same 22 private-path findings as the frozen E25 source. E26 added zero audit findings. Diagnostics privacy regressions ran in the Python suite. The Apple silicon bundle’s ad-hoc signature verifies locally. A distributable notarised build and platform release are outside this run.

## 9. E27 priorities

Prioritise visual polish and usability on real media. Gather a small blind comparison of lyrical readability, excessive motion and compositional coherence across profiles. Refine drawn text-area sizing, improve the detection of brief late transitions and add a lightweight artwork mask editor. Test more title treatments and varied subjects, then qualify actual Windows and Linux devices and the remaining wgpu surface. Preserve the separation between visual inputs and the acoustic timing publication gate.

## Local material

The private results folder contains the full export and repeat, `gallery/e26-scenes.png`, `comparisons`, `clips`, `transitions`, `artwork-proof`, `quality`, `studio-final`, `portable` and `benchmarks.json`. The initial OCR fallback and pre-polish render are retained under `full-initial` and `pre-polish`. [Handover](HANDOVER.md), [architecture](ARCHITECTURE.md) and [scene contract](CONTRACT.md) describe the build, controls and reproducible verification.
