# The prepared song

Preparation measures and recognises a song once. What it found is kept as a document,
`protoke.prepared-song/1`, so that editing, saving, reopening and exporting never depend on the
program, the models or the session that found it. It replaced a Python pickle. Nothing in it is
executed, and Protoke never reads a pickle from a project.

Reference: `prepared_song.py`. Native: `macos/Sources/ProtokeProject/PreparedSong.swift` and the
`ProtokeStudio` package. `scripts/prepared_song_oracle.py` proves on real songs that nothing is lost.

## Files

| File | Holds |
|---|---|
| `Song.json` | Named sections, readable, UTF-8 |
| `Arrays.bin` | Number lists of 48 values or more, little-endian, 8-byte aligned |
| others | Artwork layers and the ownership report, in projects only |

A list in `Arrays.bin` is written as `{"$array": BYTE_OFFSET, "type": "f8" | "f4" | "i4", "shape": [N] | [N, WIDTH]}`.
`measured: true` marks single- or double-precision measurements; others are ordinary lists. Every
value comes back bit for bit. `files` names each file with its SHA-256 and size.

A file elsewhere is written as one of these:

- `{"$path": "/…"}`: on this computer. Only in the document of a running session.
- `{"$file": "name"}`: beside the document.
- `{"$asset": "name"}`: an asset of the project's manifest. Relinking the asset is enough.

## Sections

| Section | Holds | Required |
|---|---|---|
| `song` | Name, duration, colour seed, lyric source | yes |
| `media` | Song, cover, lyrics, stems, recognised words, session files | master |
| `settings` | The look, in a session. Null in a project | session |
| `analysis` | The settings that decided what was measured | yes |
| `timing` | Baseline words of the written, performed and observed timelines, which is in use, the saved performance | yes |
| `acoustic` | E24 pilot record and projection, ownership report, vocal timeline with events and trajectories | may be null |
| `music` | Evidence per stem with offsets and identities, structure, beats, waveform | may be null |
| `direction` | Scene plan with its seed and inputs, artwork analysis with protected areas | may be null |
| `stages` | What each analysis stage did | may be null |

Unknown, unassigned and wordless vocal events are part of `acoustic.shared.timeline` and are kept.

## Who owns what

The document does not repeat what another file owns:

| Owner | What |
|---|---|
| `Song.sync.json`, `.performance.sync.json`, `.observation.sync.json` | Hand timing, locks, untimed words. Applied to the baselines when read |
| `Song.karaoke.json` | Highlighting mode and timeline choice |
| `Song.phonetics.json` | Imported sound timing |
| `Protoke.project.json` | The look, export preferences, stems, checksums |
| `Direction.json` | The approved scene plan |

So the four timings stay apart: recognised words (`media.recognised`), measured support
(`acoustic`), published words (`timing` with hand timing on top) and what is displayed, which is
computed and never stored.

## In a project

The document is the asset `prepared`, in the folder `Prepared`. It has no path outside the project
and no settings. Programs that do not know it ignore it.

Opening a project uses the document when all of this holds, and otherwise prepares the song in the
ordinary way, which keeps saved timing:

- it has this schema, and every checksum matches;
- the cover, lyrics and voice are the project's own;
- the recognised, aligned and performed words beside the song are those that were saved;
- the wanted lyrics mode, stem mode and quality are those it was made with;
- nothing asks for a stage that did not run, such as the acoustic pilot or musical evidence;
- the person did not ask to recognise the song again.

A look, a face, a seed or hand timing never makes it stale. A missing model or recogniser does not
either: none is asked. Opening writes nothing into the project.

## Older projects

A project without the document (E11 to E34 increment 5) opens through Prepare once, also without Python.
Its saved words, timing and look are used.
Saving it as a new project writes the document there. The older project is not changed.

## Changing the format

- A new optional field may be added to a section. Readers ignore fields they do not know.
- Anything else needs a new number in the schema and a reader for the earlier one.
- `prepared_song.write` refuses a field of the running studio that has no place here, so new state
  cannot be lost silently.
