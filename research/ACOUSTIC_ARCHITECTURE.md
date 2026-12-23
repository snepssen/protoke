# Acoustic architecture

How sound becomes timing, highlighting and performance. The status of each part
is in [ACOUSTIC_CAPABILITY_LEDGER.md](ACOUSTIC_CAPABILITY_LEDGER.md).

```mermaid
flowchart TD
  song[Song] --> dec[ProtokeAudio decode]
  stem[Vocal stem, supplied or separated] --> dec
  dec --> asr[Parakeet words]
  dec --> music[Music-lyrics model + channels]
  asr --> music
  music --> pub[Published words]
  music --> ev[Vocal events and channels, schema 2]
  lyr[Written lyrics] --> pub
  asr --> rec[Original recogniser words]
  pub --> ipa[IPA phoneme pass]
  ipa -->|sounds inside words| pub
  hand[Hand corrections] --> pub
  pub --> pilot[E24 pilot, opt-in]
  song --> pilot
  pilot -->|cuts inside words| show
  pub --> show[Displayed words]
  show --> lyrics[Lyric highlighting]
  show --> visemes[Mouth shapes]
  ev --> face[Face: pitch, voice, expression, light]
  ev --> dir[Auto Director]
  pilot -->|pitch and events| face
  visemes --> face
```

## Four timings, kept apart

| Timing | Where | Who may change it |
|---|---|---|
| Original recogniser words | recognition cache, `rawTranscript`, `sourceWords` | Nobody |
| Measured acoustic support | `timeline.json` (schema 2), `native-ownership.json` | Nobody. Words never edit it |
| Published words | `.performance.json`, plus hand corrections in `.sync.json` files | Preparation, then the user. Hand timing always wins |
| Displayed words | Nowhere. Computed by `performance_timing.display` | Nobody |

- Published words keep their measured ends, so two may overlap: a sound can start
  before the last one has ended, and a second singer can sing across a held word.
- `display` gives one highlight at a time. A word ends where the next begins. Two
  words that start within 20 ms are both shown, and one is highlighted.
- `acoustic_pilot.shown` fits the pilot's cuts to the displayed word. A word that
  would lose a whole sound is highlighted as one.
- A second voice is kept as its own word only when the recogniser heard both. Another
  spelling of the same moment is not added.
- Songs prepared before this change keep their corrections. They are matched against
  the earlier timeline.

**Limits.** After a second voice finishes, the held word beneath it is not
highlighted again. Hand edits still cannot create an overlap.

## Without words

Events with no word stay in the evidence as unassigned. They reach the face as
pitch, voice activity, attacks and a sound class (voiced, frication, narrow tone,
low resonance, unknown), and the director as wordless vocal activity and pitch.
Nothing names them "hum", "whistle" or "yodel": the measurements do not
establish that.

On a mix without a vocal stem, wordless events under 0.8 confidence are kept in
the evidence but do not move the face.

## Cache identity

Recognition, the music pass and the phoneme pass all include the ONNX Runtime
version in their keys, so a different runtime never reuses another's result. The
bundled runtime is pinned to 1.24.2. MLX recognition records the MLX Swift version
instead. Words saved by the compared Python release (`parakeet-mlx` 0.8.1 on MLX
0.32.5) are still reused, because hand corrections belong to exactly those words.
