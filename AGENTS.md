# Working on Protoke

Read these before you change anything they cover. They record what was tried, measured and
decided. Do not rebuild something that exists, or repeat a rejected experiment.

| Before you change | Read |
|---|---|
| Recognition, timing, sounds, vocal evidence | [Acoustic capability ledger](research/ACOUSTIC_CAPABILITY_LEDGER.md), [acoustic architecture](research/ACOUSTIC_ARCHITECTURE.md) |
| The service, the native backend, projects, export | [Native orchestration plan](research/NATIVE_ORCHESTRATION.md) and its contracts |
| What is kept of a prepared song | [Prepared song format](docs/prepared-song.md) |
| The Mac window | [Workspace](research/e28/WORKSPACE.md), [workflow](research/e28/WORKFLOW.md) |
| Rendering, faces, the visor | [Native rendering](docs/native-rendering.md), `research/e29/visual-baseline.json` |
| Priorities and known problems | [Roadmap](research/ROADMAP.md), [backlog](research/BACKLOG.md) |
| Build and test commands | [E34 handover](research/e34/HANDOVER.md), Linux: [E35 handover](research/e35/HANDOVER.md) |

[acoustic-core](https://github.com/snepssen/acoustic-core), a package of its own, runs the models (ONNX Runtime), hears phonemes
and finds where sounds start inside words. Change that there, and pronunciation, letters and display here.
`PROTOKE_ACOUSTIC_CORE` names a folder to build with instead of the pinned version.

Rules that are easy to break:

- `protokepilot` is qualified by its exact bytes. Never rebuild or re-sign it in passing. See `scripts/pilot_release.py`.
- Hand-corrected timing and saved looks win over everything, also after a model is removed or replaced.
- Python modules stay as the reference for native ports. Prove a port with an oracle, not by compiling it.
  A change to timing, looks, saving or export has to be made on both sides: `scripts/song_oracle.py`,
  `composition_parity.py`, `session_oracle.py`, `export_oracle.py` and `preparation_oracle.py` compare them.
- Never read a pickle from a project, and never prepare a song again to fill a missing field.
- The Mac app contains no Python and must not look for one. Only `PROTOKE_BACKEND` names a service, for development. Work done by Python or FFmpeg is never reported as native.
- After a change to the build, packaging, runtimes or models, check the final signed app: `scripts/packaged_health.py`
  and `scripts/native_only_check.py`.
- Keep research data, models and build output outside the repository. No private paths in files.
