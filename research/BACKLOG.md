# Protoke 2.0 issue backlog

Persistent across passes. Each entry says where it was found and what evidence exists. Update it at the end of every increment. Fixed items move to the bottom with the commit that fixed them.

**Priorities:**
- **P0:** data corruption, crashes that block ordinary use, incorrect exports, security or privacy failures.
- **P1:** significant regressions, and production functionality that is missing.
- **P2:** performance, visual refinement and edge cases.
- **P3:** research and future capabilities.

## P0

None open. The last P0, a crash on the first face change during playback caused by allocator relief running on the main actor, was fixed in `053044c` (E28 follow-up).

## P1

| # | Issue | Evidence | Planned |
|---|---|---|---|
| 1 | The acoustic pilot cannot be part of a release: every learned part reaches NUS-48E, Suno output or a voice made from it | `research/e36/LEDGER.md` | Left out of 2.0. E36 is training replacements; they beat it on real singers but not yet on produced songs Increment 3: `real-3` is an opt-in profile on the research branch. It is still behind the pilot on the songs. Increment 4: joining sounds into syllables works on licensed voices but not on the songs, where edges are missed before joining. Most missed edges are smooth sung transitions or sit under close backing voices. Increment 5: training on slowed speech and added harmony did not find more of them; real sung words are next. Increment 6: real sung words brought `real-6` to 64.8 / 62.1 on the songs, but it splits one held note too many and proposes too many edges, so `real-3` stays. Increment 7: `real-7` keeps long notes whole but loses the gain on singing; `real-3` stays, by the user's decision. Increment 8: the models tend to put both edges of overlapping sounds at one instant although the bands show two, and slow voiced transitions are never proposed. Judging proposals does not solve either. Next: separate starts and ends, and slow evidence |
| 2 | Closed in E51. FFmpeg with x264 and eSpeak NG are GPL. The Mac app carries them with their licences, and their complete source is published beside it | `scripts/media_tools.py` | Done |
| 3 | eSpeak NG is not part of the Linux package. Without it there are no sounds inside words | `research/e35/REPORT.md` | E35 packaging |
| 4 | Nobody has used the Windows window by hand. Recognition, model downloads and sound have not been tried there | `research/e35/REPORT.md` | Needs a tester |
| 5 | The portable renderer has not run on a physical Linux or Windows graphics card | `research/e35/REPORT.md` | Needs a tester |
| 7 | Builds are signed ad hoc and not notarised. The Windows package is not signed | E28 report | The user's decision, before 2.0 |

## P2

| # | Issue | Evidence | Notes |
|---|---|---|---|
| 1 | One 33–67 ms presentation gap when the composition is replaced during playback | `runs/e28/metrics/memory-after.csv`, `pacing-final.csv` | Bounded. Only on recipe install. The E30 native recipe should shrink it |
| 2 | Preview memory reaches 185–205 MB with face changes during playback (93 MB when prepared and paused) | `runs/e28/metrics/memory-stages.txt` | Bounded by the libass cache cap. Not a leak (live heap 22 MB) |
| 3 | Automatic Hybrid placement can overlap embedded titles on dense covers | E27/E28 reports | The Side and Position controls work around it |
| 4 | Before preparation, the stage shows a layout sketch, not compositor output | E28 report | |
| 5 | Preview speed control, full-screen preview, drag-and-drop, the Space shortcut and scrub-while-playing have not been exercised in the signed app | E28 report | Verify during the next in-app session |
| 6 | The curved glow adds about 0.25 ms of GPU time per frame | `runs/e29/glow/hybrid-e29-metal.json` | Accepted for visual parity |
| 7 | The ProtokeMac target has no UI test target. Workspace rules and coalescing are now tested in `ProtokeCoreTests` | E29 | |
| 8 | When JSON in a project file is malformed, the native error message is worded differently from Python's | `ProjectParityTests` | The outcome is the same (refused) |
| 9 | Native discovery hashes a project's master on every add, as Python did. That was not measured for large masters (2 MB: under 10 ms including process start) | E29 | Consider a size+mtime cache |
| 10 | The opt-in step timer in `studio_gpu_preview` (`PROTOKE_PREVIEW_PROFILE`) is development tooling inside production code | E30 | Remove when the preview path is native |
| 12 | The first artwork analysis in a new account takes about 28 s, while Apple's Vision loads its model. Afterwards 0.7 s | `research/e35/REPORT.md` | Say so in the progress text |
| 13 | The GTK part of E35 increment 2 had no independent review, and the export and backend findings had no second opinion | `research/e35/REPORT.md` | Review with the next GTK change |
| 11 | Dragging the face-size slider with a flat face takes 0.47 s per step on a full song (0.55 s before E32), because every outline is reformatted at the new pixel scale. Every other look edit takes 0.12 s or less | `runs/e30/profile-flat/look-edits-size.json` | The preview coalesces drags. A native flat renderer (E32) would remove it |

## P3 (research, after consolidation)

- Recognise unknown sounds and partial pronunciations. Reduce boundary errors.
- Recognise dense stuttering and repeated fragments. Preserve sustained articulation through pitch changes.
- Handle invented languages without forcing a known one. Broaden multilingual qualification.
- Tell backing vocals from stem leakage. Recover omitted and repeated lines.
- Improve sound-to-grapheme mapping.
- The pre-existing `protokealign recognise` failure on the E28 inputs.
- Validate correction workload and full-song accuracy independently of implementation parity.
- Extract acoustic-core. Measurements, the timing of known sounds, the phoneme recogniser and the ONNX Runtime loader are [a package of their own](https://github.com/snepssen/acoustic-core). Its `ROADMAP.md` has the rest.
- Fixed after 2.0.0, Windows: `protokealign infer`, `recognise` and `align` reported success without leaving a result, so phonemes never arrived. The temporary file was linked by name and then removed. `scripts/odd_paths_check.py` runs the packaged program and models on Windows, from a folder with letters outside the computer's alphabet. 2.0.0 opens its models from such folders too.

## Fixed

| Issue | Fixed in |
|---|---|
| Linux used the Python service for projects, previews and export | E35 increment 2 |
| Light and vignette were misplaced in small previews of the portable renderer | E35 increment 2 |
| Linux could not recognise lyrics or separate vocals without Python | E35 increment 3 |
| The portable renderer had no curved visor | E35 increment 3 |
| The Linux window did not have the E28 workspace | E35 increment 4 |
| The Windows window did not have the E28 workspace | E35 increment 6 |
| Stopping an export with its own frame source could end the whole app | E35 increment 6 |
| A composition or direction chosen just before saving, exporting or changing songs was lost | E35 increment 6 |
| The curved visor had almost no glow | `053044c` |
| Curved LED cores were paler than flat ones (31 % white mix) | `599af75` (E29) |
| libass caches grew towards 190 MB per renderer, and freed pages were not returned | `053044c` |
| The pacing metric undercounted presented frames | `4a4c26f` |
| Every look edit with a face rebuilt the face track (2.1 s flat, 3.0 s curved), because the cache key held all settings, including the font | E30 increment 1 |
| A curved-face colour, glow, position or line-count edit rebuilt its LED patterns (3.0 s). The header is now rebuilt alone | E30 increment 1 |
| My E29 report and handover added two private-path findings | E30 increment 1 |
| Flat-face colour, glow, face position, lyric position and line-count edits rebuilt the whole face track (2.1 s). They now take 0.11 s | E30 increment 2 |

## E31 additions
- P2: The native planner via CLI adds 27 ms per replan (JSON and process start). In process it would take 25 ms.
- P2: The director's image cache in the user's Caches folder is never trimmed (369 MB, 285 files on the development Mac). It needs a size limit.
- P2: `music_structure.analyse` and artwork analysis are still Python. The director's images are native since E34 increment 6.
- P3: The director parity tests take 106 s in an unoptimised test build (383 s before they ran in parallel).
- Fixed: The in-app check of Auto and Regenerate with the native planner is done.
- Fixed: Director-mode previews recompiled the whole recipe on every edit (1.4 s). They are now cached (20 ms).
- Fixed: The quadratic `_simplify` loop made a replan take 1.4 s. It now takes 0.19 s, with identical output.

## E32 additions
- P3: The native director and face tools fall back to Python silently. A log line would show it. (Analysis stages report theirs since the acoustic reconciliation.)
- P2: Over bright artwork the LEDs look dim and see-through whenever a performance drives their light, on the flat and the curved face. Raising the minimum brightness is a design choice for the user.
- P2: Flat-face director edits take 0.45-0.48 s, over the 250 ms target. The remaining time is mostly Python writing the subtitle text and reading the drawings.
- Fixed (E34 increment 1): Vocal measurement and evidence projection were Python.
- P3: The parity oracle has no real acoustic timeline, only synthetic ones.
- Fixed: Director edits took over 3 s because the face was rebuilt in Python. Curved now takes 0.25 s and flat 0.48 s, with identical output.

## E33 additions
- Fixed: The music-lyrics model runs again (E33 increment 2). It had been missing from builds since E23.
- Fixed: The phoneme (IPA) pass runs again (E33 increment 3). It adds sounds inside words and no longer moves or drops words.
- Fixed: Words that overlapped the one before were dropped from the timeline. Maybe One More without a lyric sheet lost 21 words this way.
- P2: Compressed songs (MP3, AAC, Opus) decode natively with tiny differences from FFmpeg. Files with more than two channels, and Linux and Windows, still use FFmpeg.
- P2: Few words get phoneme sounds: 180 of 1,757 on isolated vocals, 2 of 215 on the Maybe One More mix. The acoustic pilot is the better source for sounds inside words.
- P3: The `acoustic inference` CI workflow now links the runtime with `macos/onnxruntime-library.sh`. It has not been run.
- P3: `scripts/check_native_ipa.swift` still needs the old Swift package. It is a research probe.
- P2: Test the music pass's low-memory mode on a Mac with 8 GB. The standard mode peaks at 4.0 GB or more.
- P3: E13's word timing saved 39 more fixes than the music pass on each partition but moved six correct starts. Trimming overlaps (E33 increment 3) now saves 41 and 32 without a model, so any gain on top must be measured again.
- Fixed (E34 increment 2): Automatic recognition on Apple silicon needed Python packages (MLX). The service that calls the native tool is still Python.
- P2: Native recognition peaks at 3.1 GB on a four-minute song. Not tested on a Mac with 8 GB.
- P2: MLX and ONNX Parakeet disagree on Maybe One More (194 and 228 words). Not judged against the lyrics.
- Fixed: Cancelling during recognition waited for the current part to end in clients that prepare in-process. It now takes about half a second with the native engine.

## Acoustic reconciliation additions
- Fixed: Pilot highlights vanished for words whose start falls between samples, which is most words since the music model came back.
- Fixed: Published words were cut to avoid overlaps. They keep their measured ends now, and only the display is cut.
- Fixed: Songs with hand-corrected timing got no vocal evidence for the face and director.
- Fixed: A missing or failed analysis stage was silent. Each song now lists its stages.
- Fixed: The performance and phoneme caches did not record the ONNX Runtime version.
- Fixed in E51: every file opened from Finder added a tab, and macOS restored them at the next launch. The app has one window now.
- Fixed before release of this pass: the recognition stage sent its runtime as an object, and the Mac app could not read any freshly prepared song. The service now refuses a wrongly typed record, and a Swift test decodes a real packaged song.
- P2: After a second voice finishes, the held word beneath it is not highlighted again.
- P2: Vocal events need the music model to be installed, although the activity detector itself does not use it. A song without the model loses the events too.
- P2: The pilot can divide a wrongly recognised word when no lyrics contradict it.
- P3: E13's word timing still adds 22 and 24 fixes on the new baseline but moves 6 correct evaluation starts. Best candidate for a later accuracy pass.
- P3: The E6-E7 counter-line rule was never brought into the app. It needs a separate backing stem and a second model run.
- P3: `packaged_health.py` needs the models installed, so CI cannot run it yet.

## E34 additions
- Fixed: Opening a saved project showed and exported the app's current font, colours, lyric position and effects instead of the project's. Every song now returns its whole look.
- Fixed: With the Compatibility renderer, look edits made after preparing never reached the export or a saved project. With the native renderer, an edit made just before Export or Save could be missed.
- Fixed: Look edits made just before opening another song were lost.
- Fixed: Replacing the artwork did not refresh the preview.
- P1: The app needs libass, FFmpeg, ffprobe and eSpeak NG from Homebrew, and bundles none of them. Not Python, but it breaks the same goal.
- Fixed in increment 4: A build without `PROTOKE_ONNX_LIBRARY` or `PROTOKE_MLX_SWIFT` lacks native inference, and nothing stopped such a release build.
- P2: Turning the equaliser on after preparing with it off uses an analysis without bands (found by reading, not reproduced). Projects opened from their prepared song measure the bands when asked.
- Fixed in increment 6: Compatibility overwrote the black or framed background of a composition with a plain crop. Since E27.
- Fixed in increment 7. Was P2: A song with artwork cannot be prepared without NumPy.
- Fixed in increment 6: The random colour seed of a prepared song was not saved.
- P3: The native voice measurement is not faster than Python (0.57 s and 0.44 s on a four-minute song).
- Fixed in increment 4. Was P2: With the Auto Director on, lyric colours come from its palette, but the Highlight, Active and Inactive colour controls stay enabled and do nothing. Since at least E31. Disable them or say so.

## E34 increment 2 additions
- Fixed in increment 4. Was P1: `scripts/release.py` re-signs `protokepilot`, so its checksum no longer matches the qualification and the pilot is refused in a release archive. Predates E34. Notarisation needs a new signature, so the qualification has to identify the program without its signature. That is an acoustic qualification change and needs its own documented pass.
- Fixed in increment 7 for native separation. Was P2: Separated vocals are cached by path, size and date (`separate/base.py`). A moved or copied song is separated again, its words can differ, and hand corrections beside it may be dropped. Key it by content.
- P2: Native MLX recognition peaks at about 3 GB on a full song. Not tested on a Mac with 8 GB, or on macOS 14 and 15.
- P3: SwiftPM warns that `swift-numerics` comes from two places when MLX Swift is a local checkout, and will refuse it in a later version.
- P3: Under Automatic, a song with saved words from one Parakeet keeps them when the other would now be chosen. Choose the engine by name to recognise again.

## E34 increment 3 additions
- Fixed: Downloading a recognition model needed Python, could not be continued or stopped, and could start by itself while preparing a song.
- Fixed in increment 7 for MDX-Net. P2 for Demucs: it is outside the model store, downloaded by Python, unpinned and without a checksum, and also while a song is prepared.
- P2: A real download from Hugging Face through the store has not been run. All tests used a local address.
- P3: A server that ignores ranges and gives no length makes a cut download start over, and needs room for a second copy.
- P3: A song (not a project) last prepared before this increment has its refined words only in the cache. If the app is updated and the music model removed before it is prepared again, it gets the recogniser's timing.

## E34 increment 4 additions
- Fixed: The window needed the Python service to open. It now starts with the first operation that needs it.
- Fixed: Nothing said that Python had done a part of the work after a native tool failed. Settings and Support now count it.
- Fixed: When the Python service stopped by itself, the window could not leave its queue.
- P2: There is no deliberate **Apply Look to All Songs** for batches. A look must not carry over by itself.
- P2: A Developer ID release has not been made. The requalification was tested with an ad-hoc hardened signature.
- Fixed: The Intel release build and its ONNX library run on GitHub's Intel Mac (E35 increment 7). Recognition there has not been timed.
- P2: `packaged_health.py`, `studio_oracle.py` and `native_only_check.py` do not run in CI.
- P3: The Python service closes the connection when `component-stop` names an unknown component.
- P3: Two presets whose names differ only in how an accent is stored look the same in the list.

## E34 increment 5 additions
- Fixed before release: Foundation spells accents in new file names differently from the manifest, which would break a project copied to Linux or Windows. `ExactFiles` keeps the name.
- Fixed in increment 6: The app could not locate a project's moved files. It only named them.
- P3: A computer that stops during a save can leave a hidden folder beside the destination. It is never taken for a project.

## E34 increment 6 additions
- Fixed: An expressive face crashed a song with drum or bass stems.
- Fixed: Saving a reopened project lost the acoustic pilot's record of which sound belongs to which word.
- Fixed: Saving after replacing the artwork kept the analysis of the old picture.
- Fixed: A proof clip lost sound-group highlighting.
- Fixed in increment 8. Was P1: Projects saved before this increment needed opening and saving once with the Python service.
- Fixed in increment 7. Was P2: Artwork replaced in native-only mode stays still, and musical sections are missing when the Auto Director is first switched on.
- P2: Beat motion in FFmpeg Compatibility is not repeatable. The same command on the same files gave between 113 and 146 different frames of 420, down to 16 dB on one frame in extreme mode, because timed commands race the filter threads. It was like this before and affects Python exports equally.
- P2: The missing-files sheet was opened in the signed app, but choosing a file in it was not clicked through. `ProjectWriterTests` cover what follows.
- P2: Compatibility export uses about 1 GB of memory, mostly FFmpeg and its motion maps. Metal uses under 100 MB on a short song.
- P3: The Compatibility path does not look for a hardware encoder on Linux and Windows natively, and a proof clip on the portable renderer is not native.
- P3: `protoke song` is missing from the tool's usage text.

## E34 increment 7 additions
- Fixed, in both languages: Lyrics from TextEdit kept stray letters from its Unicode codes, and emoji came out broken.
- Fixed, in both languages: An `.rtf` lyric file beside a song was read as raw text.
- Fixed, in both languages: A repeated phrase over published words stopped the preparation.
- Fixed natively: Saving a song that was never measured kept only its voice stem and lost the drums and bass.
- Fixed natively: Separating a song not mastered to full level left music in the voice. The Python separator still does.
- P2 (was P1): The MDX-Net separation model has no stated licence. Its developers let other apps use their models with credit, so it stays an optional, credited download (E51). A clear answer from them would be better.
- P2: Drums, bass and other instruments cannot be separated natively.
- P2: Separation runs on the CPU: about 20 s for a 30 s song. Core ML was up to twice as fast in a trial and is not used.
- P2: Downloading the separation model from GitHub through the store was not tried. The installed copy was used.
- P2: Compatibility exports of 25 to 30 s songs peaked at 2.9 GB, more than the 1 GB noted in increment 6.
- P3: A cold preparation of a four-minute song is slower than with Python (134 s against 111 s, one run each).

## E34 increment 8 additions
- Fixed: The Mac app contained the Python service and fell back to it.
- Fixed: Scenes made by the director before E26, MacWhisper and the built-in checks needed Python.
- Fixed in E51 for the phoneme pass: the Mac app brings eSpeak NG. The acoustic pilot stays tied to the installed copy it was qualified with.
- P2: MacWhisper was tested with stand-ins only, not with the real program.
- P2: Demucs has no native version. A native one needs an ONNX model whose weights have clear terms.
- Fixed in E51: `media_tools.py` found no licence text for glib and leptonica. The app no longer contains them.
- P3: An unknown operation on a song answers that preparing is not possible, which is the wrong message. The Mac app never sends one.
- Fixed: On a Mac without Homebrew, Set Up for acoustic recognition stopped at eSpeak NG before it downloaded the music model, so word timing stayed rougher. The models come first now, and the message says what is missing.
- P3: The app's MLX library contains source paths of the build folder, used in its error messages. They name no person.
- Fixed: The phoneme model and the second speech recogniser could not be downloaded (404). Their pinned commits no longer serve the files. It affected every new user, and only a real download showed it.
- Fixed: A phoneme model that could not be downloaded also blocked the music model.
- Fixed: Diagnostics named Python as the component of events that no longer involve it.
- P2: Pinned models depend on repositories others can rewrite or remove. Consider a mirror for 2.0, where the licences allow it. The separation model states none.
- Fixed: Settings said "Model not installed" for the acoustic pilot, which nobody can install. It now says that it is not part of this version.
- P2: The app was not tried on another Mac, or in a real account on a Mac without Homebrew.

## E47 additions
- P1: macOS splits accented letters in program arguments, so eSpeak reads words like "på" wrongly in the existing phoneme pass (`ESpeakPhonemizer`) and in the pilot's lattice. Words with accents get wrong sounds, which can affect ordinary word timing. Fix by writing to eSpeak's input, as `WordSounds` does. Measure timing first; the pilot's helper is qualified and must not change on the way.
- Done: Experimental sound timing was checked by ear on 100 words from eight songs (result). A test on unused material remains.
- P2: In 38 of those 100 words the E3 hand timing starts before the word does (34 to 50 ms in the middle). The app's word correction was judged against such timings; check that reference before relying on it again.
- P2: Experimental sound timing is macOS only.
- P3: The English letter fallback has no independent check.

## E48 additions
- P2: Over half of the wrong cuts belong to dictionary sounds the speaker did not make. Needs evidence that a sound is there at all (E46).
- P2: Sound timing with the app's own word edges on songs nobody has used is untested.

## E49 additions
- Fixed: Highlighting could draw parts shorter than two frames, and a sound could take the place of a syllable.
- P3: The learned judgement of cuts gains nothing where the wrong sounds are not the dictionary's usual ones. Do not spend the 35 sealed speakers of module 2 or Lem on it. Better evidence that a sound is there at all remains the open question (E46).
- P2: What was learned on Norwegian speech shows no visible gain on 100 marked words of English singing. Needs singing with marks of what was really sung, free to teach with.
- P3: Repeated word starts are found too rarely to be shown (40 % at 1 % false alarms).
- Done: Lem was read without `pyarrow` (parquet50.py).

## E50 additions
- Fixed: a word cut short by the next one could keep a last part of 10 ms, too short for one picture.
- P2: With the lyrics of another song, the ordinary matching keeps only a few words (7 of 174) and says nothing about it in Media. Warn when most heard words find no place.
- P2: Sound timing on lyrics sung by unseen singers, with edges the app finds itself, is untested. Lem is used up.
- P3: In *Adaptive*, a syllable just under four frames can give way to a clear sound beside it (6 of 804 cuts).
- Fixed in E51: sounds are looked up as English in every song, so cuts inside words of other languages were guesses. Words that are not surely English stay whole.
- P3: The app and the research code agree less on singing (96.2 % of cuts within 10 ms) than on speech (98.6 %), without a difference in accuracy.

## E51 additions
- P1: The present code, the Intel media tools and the signing step have never run on GitHub's machines. Needs the owner's yes to push.
- P1: Nobody has started the app on a real macOS 14 or 15. Every file in it asks for 14.0.
- P2: 4 % of English words lose their sound timing because their language was not sure.
- P3: Sounds in other languages could be looked up in their own language, which eSpeak NG can do. The timing was only tested with English and Norwegian.

## E52 to E54 additions
- P2: Sync cannot change a word's text. Corrections go through the lyrics (Edit Lyrics).
- P2: A word in a stretch the recogniser joined gets an estimated share of it, marked provisional.
- P3: Fixed Focus boxes run left to right, also for right-to-left lyrics. In portrait the default box makes long words small.

## E58 and E59 additions
- P2: In *Artwork with character* the face can stand on the cover's title. Its place is only the *Placement* setting.
- P2: Without a graphics card a performance draws 2 to 3 frames a second (four cores), so the preview is not smooth there.
- P2: Section detection depends on the master's loudness.
- P2: Right after a fresh preparation the face track differs very slightly from the one a saved project gives.
- P2: Preparing a saved project again draws a new colour seed, and with it another order of *Shuffle*.
- P3: A section of many minutes keeps one arrangement. The saved score of a long song is large, 17 MB for 18 minutes.
- P3: The strobe's scrolling spectrum is a still wash in the native renderers.
- P3: The engine still answers `automation-*` requests, for older songs and the parity checks.
