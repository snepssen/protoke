# Portable projects

Prepare a track and choose **Save Portable Project**. Select a new folder. Use **Add Folder** to open it on another desktop. Protoke imports the master from `Protoke.project.json` and uses the existing timing and companion files for editing and rendering.

The folder holds the original audio, artwork and lyrics when available, selected stems with content identities, role and original offset, raw transcript, available performed occurrences, timing corrections, approvals, visual routes and output format. On macOS, the save panel offers separate controls for embedding media and including available acoustic evidence. The project save endpoint supplies the same options on each desktop. Portable evidence belongs with the project. Extracted feature vectors, decoder caches and model installations belong to the receiving machine. They are rebuilt using the existing content-based cache keys. An approved timing or a saved performed-occurrence snapshot remains valid when the same media moves to a different absolute path.

The version 1 manifest references assets by relative paths and SHA-256. A referenced manifest can keep external files in place. The normal song-folder workflow continues to work, including projects saved before manifests existed. Use `python portable_project.py Protoke.project.json --verify` to inspect immutable asset hashes and missing files. Use `--relink ASSET PATH` to verify and relink a moved asset. Packed projects restore the expected relative location. Referenced projects can point to the replacement directly. Master relinking brings timing sidecars forward and refuses to replace conflicting edits. A separate destination means copying audio once. Identical immutable files can share a hard link within the folder when the filesystem supports it.

Keep supplied lead and backing stems independently identified. Their provenance, clocks, raw recognition and performed timelines are the inputs for the next acoustic work. Better separation will require empirical alignment comparisons on the same recordings. The rendering and preview paths consume the prepared timeline without changing recognition rules.

## Auto Director snapshots

An E26 project can also carry `Direction.json` as the immutable `direction` asset in the version 1 manifest, including in referenced projects. It stores the seed, selected profile and axes, scene choices, layout, and aligned visual control channels. Opening verifies the asset’s SHA-256. A changed master, artwork or protection mask, stem content or offset, published word clock, or director control can cause the plan to be rebuilt. Since E58 it also holds the song’s performance score, which is used as it is for as long as what it was made for is the same. Media paths may change without changing the saved plan. A project without this asset opens through the existing workflow.

Artwork correction is optional. Place a grayscale `ArtworkName.protect.png` next to the artwork with matching dimensions. White marks areas to preserve. Protoke can pack the mask with its original artwork. The mask and director snapshot do not replace transcript or timing assets.

## Karaoke composition (E27)

The optional `compositionMode`, `artworkFraming`, `compositionSide` and `compositionFace` settings restore the new layout alongside the existing `lineCount` and face settings. Older manifests without a composition mode keep their saved layout. The app can switch them to Artwork, Protogen or Hybrid from the live preview. This changes presentation on the existing clock. The optional Matrix shell visibility lives in `visorControls.showShell`.
