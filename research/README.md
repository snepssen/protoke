# Development notes

- [Roadmap](ROADMAP.md) and [backlog](BACKLOG.md): what is done, what comes next, and known problems.
- [Acoustic capability ledger](ACOUSTIC_CAPABILITY_LEDGER.md) and [architecture](ACOUSTIC_ARCHITECTURE.md): what listens to a song, and how far each part is trusted.
- [Native orchestration](NATIVE_ORCHESTRATION.md): how the application works without Python.
- `e9` to `e35`: the notes, scripts and results of each development pass.

Twenty-two older files are not here, mostly handovers and reports from passes E13 to E25, because they name folders on
the maintainer's computer. Frozen manifests hold checksums of them, so they were left out rather than changed. A few
scripts and manifests still refer to them. Those passes cannot be repeated from this repository alone.

The recordings, model weights and datasets are not published either. Some acoustic models were trained on NUS-48E, which
is licensed for research only. The experimental pilot that uses them is not part of any package.

In commands, `$R` is the maintainer's folder of recordings and results.
