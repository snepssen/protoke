# Protoke E10 · offline research

Start with [the findings](REPORT.md), [frozen protocol](protocol.md), [configuration](config.json) and [numerical results](benchmark.json). The reviewer and weights are research-only. The installable app does not import this directory.

## Review on the Mac

Open **runs/e10/Review.html** in the research directory. Keep the adjacent MP4s in place. The file embeds short, restricted annotated audio examples. Keep it private. To also access E9 at the playhead, double-click **runs/e10/Open E10 Microscope.command** with the SSD mounted. Stop the local server with Control-C. Only the five registered E3 cases support E9 deep links. The other cases have the same synchronised E10 review controls.

Choose a recording or a control. Click the waveform, step a frame or slow playback. Cyan and coral vertical lines are detector hypotheses. Shading means continuity score above 0.8. The waveform shows lead peak magnitude per display column, except for the mix-only and synthetic controls. Playback uses the master excerpt. The chart samples curves for display. Native composition runs at 30 fps. The clock reports the browser media position in master samples and is subject to player latency.

The disagreement buttons jump to three high-yield one-second windows. For a sustained tail, listen for a fresh consonant. For percussion and the objections, listen for a renewed attack. These are inspection prompts, with no labels required for this pass. The separate anchor panel auditions sung reference words with competing paths and per-group correctness at known word boundaries. An asterisk marks secondary acoustic support. The final section compares the two profile transitions. Use the paired movie for an exact common playback clock.

## Reproduce in a new scratch directory

Use the E9 environment, cached E6 takes, E8 timeline, frozen E9 benchmark and original E3 registrations. Ensure the archive is mounted. E10 uses local MLX Parakeet, the qualified native music aligner and its frozen music-lyrics model. Check the [research dataset terms](https://huggingface.co/datasets/guey-khala-mari/NUS-48E) before retrieving the extra takes. The pilot downloads missing inputs from the pinned revision and checks their hashes. Models, audio, production assets and caches stay out of Git.

Set PROTOKE_RESEARCH_ROOT, E9_PYTHON and STEM_FORGE_WORKER as in E9. Set E10_ALIGN and E10_RENDER to the two packaged helper executables, SUNO_PRODUCTION to the archive's Suno Production folder and E10_DIR to a fresh writable output directory. FFmpeg and ffprobe must be on PATH. The comparison script reads the original generator using Git object eba2762. The production checkout stays untouched.

```sh
./run.sh pilot
./run.sh evaluate
./run.sh visuals
./run.sh test
./run.sh serve > "$E10_DIR/scope.log"
```

For automated browser checks run `node check.cjs` from this folder in another terminal with E10_DIR, Playwright and CHROME set to an H.264-capable browser binary. The check saves the plots and screenshots. The optional paired clip is made with `bash pair.sh`. Run the repository release check from its root with the Protoke interpreter and no research PYTHONPATH. The movement and mouth regression tests run without any research assets.

## Evidence map

- The frozen SSD benchmark contains continuity.json with per-condition and per-singer results at all tolerances, dev.json, alignment.json, coverage.json, paths.json, chant.json, passages.json, stability.json, validation.json, throughput.json, the model, native and browser evidence, videos, charts and layer documents.
- The E10 run folder also holds raw recognition outputs, filtered and source tracks, input manifests, frame curves, temporary absolute native recipes, caches and numerical arrays. Recipe paths are machine-local scratch data. No production project format changes.
- In the arrays, t and peak lists are excerpt-local sample indices. Add the origin from the sidecar. In passages.json each grid row gives absolute seconds, lead RMS dBFS, median valid pitch in Hz or zero, pause, repeat, frication and continuity scores, then backing RMS dBFS. Missing backing uses a silent placeholder. Copy probes give correlation and two local sample offsets. Lattice paths use the take chunk offset in the clip ID. The chant uses absolute master samples.
