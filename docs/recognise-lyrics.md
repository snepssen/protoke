# Recognise lyrics and export karaoke

1. In **Media**, add a song. Protoke looks for same-name companions beside it. You can paste written lyrics or choose a lyric file. A neutral background is available when you omit artwork.
2. Select **Prepare**. When it finishes, the performance timeline is ready to play.
3. Use **Review passages** if you want to inspect a provisional phrase, an addition, a repetition or a passage with word-level highlighting. Select a word to move or trim it. **Phonetic Review** opens the acoustic report and alternatives when available.
4. In **Export**, check the destination and export the video. Uncertain timing is eligible for export. When the evidence does not establish a written placement, the performance can omit it. Legacy untimed lyrics still display without an individual highlight.

## Acoustic timing

Open **Settings** and find **Acoustic recognition** to check whether the optional IPA model is installed. Download or repair requires a separate choice. Protoke fetches the pinned 318 MB model and its matching vocabulary and checks both files. Installed model files stay available offline. The selected ASR engine still supplies word timing if phonetic analysis is unavailable. The ONNX-enabled Mac build also needs eSpeak NG. The acoustic decoder currently uses English pronunciations.

The app validates an adjacent timed transcript or stem against the song clock. Ambiguous companion files appear as choices in Media. When vocal separation is enabled, Protoke can prepare a stem with its installed separator. The processed voice supplies recognition. The original mix stays in the exported video.

On Apple silicon, compatible Parakeet MLX versions process long recordings in overlapping one-minute sections to bound memory use and keep word times on the original clock. [Parakeet MLX chunking](https://github.com/senstella/parakeet-mlx#python-api-quick-start)

## Supplied lyrics own the words

When a song has written lyrics, they are shown word for word. What the recogniser heard only gives them their time.

- A word **heard differently** keeps its spelling and takes the time of what was heard. Sync marks it, with the heard word.
- A word **without timing** is shown but not highlighted.
- A phrase sung more often than written stays, as a repeat. Other words that were **heard, but are not in the lyrics**, are listed and not shown.
- A whole line without any room in the recording is listed as **not found in the recording**.
- When most of the lyrics cannot be found, Protoke says that they may belong to another song.

Times you set by hand always stay. Opening a song that was prepared before this puts its written words back and keeps its times.

## Sound timing inside words (experimental, Mac)

**Sound timing** highlights syllables and sounds inside a word where they are heard clearly. It is off by default and never moves a word: other words are highlighted whole, as before.

1. In **Settings**, set up **Sound timing (experimental)**. It also needs **Acoustic recognition** and eSpeak NG; Settings and Media say what is missing. Its model is a download of 0.8 MB from [its own release](https://github.com/snepssen/protoke/releases/tag/sound-timing-1.0.0), checked against its checksum.
2. In **Media**, under Analysis, turn on **Experimental sound timing**, then prepare the song.
3. In **Sync**, choose under **Highlighting**: Word, Syllable, Sound group or Automatic adaptive.

A word stays whole when its sounds are unclear, when a part would be too short to see, when you have timed it by hand, or when the song could not be analysed. Removing the model does not change songs you have saved. Pronunciations are read as English.

## Presentation

In Sync, **Highlight** can follow the adaptive choice or use a fixed phrase, word, syllable or progressive mode. Adaptive mode selects readable phrases for dense bursts, supported syllables for ordinary singing and progressive graphemes for supported sustained sounds. Short or unsupported syllables fall back to word highlighting. The visor can use supported phones on their measured clock. Vocal activity can animate the visor in gaps without assigning extra lyric text.

Use **Review passages → Use original recognised timings** to compare raw observations. **Use reconstructed performance** returns to the editable performance and its corrections. Existing projects with compatible manual Sync edits or a published Phonetic Review report retain that draft and its locks.

## Saved work and interrupted processing

Recognition keeps written lyrics and observed speech available separately. It caches the audio analysis by recording, chosen stem, ASR and model inputs. Editing the written lyrics can rerun reconciliation with the same acoustic posteriors. Changing the presentation updates the existing track. **Stop Processing** cancels the worker. **Resume Preparation** resumes the queue and reuses complete cached results.

Protoke creates managed files adjacent to a writable project for its reconstructed performance, human timing corrections and presentation choices. To reopen the project, add the same audio again. No manual report import is necessary. A newly generated project can use recognised timings while preserving a separate reconstructed draft. Previous `.sync.json` and approved `.phonetics.json` files remain supported.

The Windows and Linux frontends use the shared preparation and render service. Acoustic inference in this pass was exercised on the native Mac build.
