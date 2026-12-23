# E23 handover

E23 is isolated on codex/protoke-e23. It starts at the frozen E22 tip 6318b9f, with E22 protocol d6edc2d. The E23 preregistered numeric and publication scope is 310723d. Check the current local E23 commit and signed build metadata together.

The build is experimental. Use its queue-local **Experimental acoustic pilot** toggle, then **Recognise Lyrics**. An exact available projection enables supported characters. The same app remains usable for normal whole-word export. The private E9/E10 research bundle is optional and is never embedded in the app.

## Reproduce

Use the existing research Mac environment from a worktree and the mounted research SSD. Choose a new run directory. The E22 verified artefacts are inputs. Set the host’s model cache only if the local ASR experiment needs it.

```bash
cd research/e23
source ./env.sh
trial="$R/runs/e23-check-$(date +%Y%m%d-%H%M%S)"
./run.sh "$trial"
(cd "$trial" && shasum -c results.sha256)
```

To launch the locally built signed app against the prepared private fixture cache, pass the environment only to that process. The default installation points at the normal user runtime and has no pilot device activation.

```bash
source ./env.sh
pilot="$R/runs/e23"
PROTOKE_PYTHON="$P" PROTOKE_E23_CACHE="$pilot/pilot-cache" \
  PROTOKE_E23_WEIGHTS="$pilot/private-weights.json" \
  ../../macos/dist/Protoke.app/Contents/MacOS/ProtokeMac
```

Select Pilot performance.wav from the run’s studio-fixture folder. The folder contains existing fixture recognition and registered companion sources. Studio discovers these and the strict projection automatically. For a clocked audition, use Sync and seek to 2.10 seconds before opening Render Preview. The tested literal prefix inside face is visible there.

## Local SSD deliverables

| File or directory | Purpose |
|---|---|
| benchmark.json, parity.json, prospective-inventory.json | Consolidated measured evidence, native vectors and local corpus lineage. |
| vectors, native-regression.json, memory-summary.json | Portable reference vectors, same-clock comparison, cancellation and compact-memory evidence. |
| full-song.json, full-song-native, source-workflows.json | Eight complete source analyses, registered lane comparisons, local extraction and ASR. |
| strict-projection.json, pilot-cache | E22 strict-compatible mappings and E23 computed evidence. Retained separately from user projects. |
| studio-benchmark.json, studio-reopened | Studio recognition, all four modes, lock-safe presentation, project reopening and export results. |
| render-comparison | 30 and 60 fps native videos with audio, decoded frame stills and adjacent preview comparisons. |
| studio-fixture/Pilot performance.mp4 | Complete local native export of the seven-second fixture. |
| inputs.json and results.sha256 | Verified input identities and output manifest. |
| Signed bundle archive under the results directory | Local Apple silicon build. The archive excludes research weight and audio files. |

See [REPORT.md](REPORT.md), [RESULTS.md](RESULTS.md), [SCHEMA.md](SCHEMA.md) and [NATIVE.md](NATIVE.md). Keep the E22 strict path scoped while porting the remaining acoustic ownership and partial pronunciation components.
