# Acoustic capability ledger

What each piece of the E3–E24 acoustic research became, and whether the shipped
app runs it today. The research archives are the source for what was tried. The
packaged app is the source for what works. Update this file whenever a
capability is adopted, moved, disabled or replaced.

Last checked: 22 December 2026, on the signed app built from `claude/protoke-e30`.

**Decision:** adopted, experimental (opt-in), rejected, superseded, or research
only (never wired into the app).
**Runs today:** checked with `scripts/packaged_health.py` on fresh audio, unless
the row says otherwise.

All evaluation excerpts have been used in many passes. No figure here is a blind
test. The sound annotations are one listener's, at medium to high confidence.

## Lost and restored

Compiling, an unchanged helper checksum and passing render tests caught none of these.

| Capability | Stopped | Cause | Restored | Guard now |
|---|---|---|---|---|
| Music-lyrics model: word timing, vocal events, channels | E23 builds, until E33 increment 2 | Built without ONNX Runtime. The stage returned nothing and said nothing | `f65a517` | Stage record, packaged test |
| Evidence for the face and director on newly prepared songs | Same period | It comes from the same pass | `f65a517` | Same |
| IPA phoneme pass | Same period | Same missing library | `1a06190` | Same |
| Acoustic pilot highlights on screen | E33 increment 2, until this pass | Music-model word starts fall between samples. The pilot's rounded copy could start up to half a sample before the word, and the display check then refused the whole word. The stage still said "ready" | This pass | Unit test. The packaged test counts words **shown**, not just found. Seen in an exported video |
| Vocal evidence for songs with hand-corrected timing | E33 increment 2, until this pass | Keeping the timing skipped the whole pass | This pass | Stage record says timing was kept and events measured |

**Release archives.** Signing changes the helper's bytes, so the pilot was refused in every release. Fixed in
E34 increment 4 without changing the app's check: an ad-hoc release ships the qualified bytes, and any other
signature is qualified again on E24's archive and fresh audio (`scripts/pilot_release.py`). The helper itself and its
qualification for this Mac are unchanged.

**Kept with the song.** Since E34 increment 6 a saved project carries all of this evidence: the recogniser's words,
the refined words, the pilot's record and ownership, the vocal timeline with its unknown and wordless events, and
what every stage did ([prepared-song.md](../docs/prepared-song.md)). Opening it needs no model and asks none.
Until then a reopened project lost the pilot's ownership record at its next save.

## Lexical evidence

| Capability | Origin | Source and native code | Needs | Production entry | Runs today | Decision and evidence | Limits |
|---|---|---|---|---|---|---|---|
| Parakeet, MLX | before E3, native in E34 | `ProtokeMLX`; `transcribe/mlx_parakeet.py` is the reference | MLX Swift 0.32.3, model | `protokehear recognise`; Automatic on Apple silicon | Yes | Adopted. Same words as `parakeet-mlx` on 10 recordings (3,311 words), identical times on 9 | One boundary differs by 0.08 s on the tenth. About 3 GB |
| Parakeet, native ONNX | E33 | `ProtokeRecognition` | ONNX Runtime, model | `protoke recognise`; the ONNX engine | Yes (E33 check: 11 recordings, 2,341 words identical to `onnx-asr`) | Adopted, not the default | 2.5 times slower than MLX, 3.1 GB |
| Voice separation | native in E34 | `ProtokeSeparation`; `separate/uvr.py` is the reference | ONNX Runtime 1.24.2, MDX-Net model (67 MB) | Prepare, when no stem is supplied | Yes | Adopted. On four 30 s excerpts, words matching the real stem (of 209): native 198, Python MDX-Net 196, Demucs 192, full mix 187 | Voice and accompaniment only. The model has no stated licence |
| Constant ASR shift (−77 ms) | E4 | `scripts/e4_reconcile.py`; inside the E5 fusion | – | With the music pass | Yes | Adopted through E5. The largest single gain in E4 (430 to 321 held-out fixes) | Not applied when the music pass cannot run |
| Written-lyric reconciliation | before E3, native in E34 | `ProtokeStudio`; `lyrics_align.py`, `lyric_sync.py` are the reference | – | Prepare, when lyrics are supplied | Yes | Adopted. 3,279 cases equal | |
| Music-lyrics model, start refinement and gap filling (M3) | E5b | `MusicLyricsModel`, `Fusion.fuse` | ONNX Runtime 1.24.2, 588 MB model | `protokealign perform` | Yes | Adopted. int8: 399/242 fixes, dev/eval | About two minutes and 4 GB for a four-minute song, first time only |
| Passage arbitration | E8a | `Fusion.arbitrate` | Same pass | Same | Yes | Adopted. It does **not** change the excerpt score (394/241 before and after, fp16). It repairs passages in another language | Few passages qualify |
| Repetition groups | E8a | `Fusion.repetitions` | Same | Timeline `repetitions` | Yes | Adopted as evidence | Low recall. Detecting repeats from sound alone failed its E6 evaluation |
| IPA phoneme pass | before E3, tested E5 | `NativeONNXPhonemeModel`, `ProtokePhonetics` | ONNX Runtime, 318 MB model, eSpeak NG | `performance_timing.recognise` | Yes | Adopted for sounds inside words only. Its word timing was worse (565/322) and is not used | Sounds in about 1 word in 10 on isolated vocals, 1 in 100 on a mix |
| Counter-line rule (second voice) | E6–E7 | `scripts/e7_backing.py` | A separate backing stem, a second model run | None | – | **Never implemented** in the app. 14 to 21 of 23 on one development song | Tuned on the song it was scored on |
| Lyric reconstruction, stage 1 / stage 2 | E7 | `scripts/e7_reconstruct.py` | – | None | – | Stage 1 adds 3 words: research only. Stage 2: rejected | |
| Sylla-600M | E5 | – | GPL weights | None | – | Assessed only. Never downloaded | Licence |

## Independent acoustic evidence

| Capability | Origin | Source and native code | Production entry | Runs today | Decision and evidence | Limits |
|---|---|---|---|---|---|---|
| Lyric-free vocal events and channels (level, pitch, voicing, centroid, bands) | E6–E7 | `ChannelAnalyser`, `Activity`, `Timeline`, schema `protoke.acoustic-performance/2` | `protokealign perform` | Yes | Adopted. 82 % of sung frames, 7.7 % false alarms | Endings are weak. Needs the music model to be installed |
| Shared evidence for review, face and director | E11 | `ProtokeVoice`, `ProtokeStudio`; `performance_evidence.py` and `music_structure.py` are the reference | Prepare | Yes | Adopted. No differences in `scripts/music_oracle.py` | Native on macOS |
| Spectral features, learned attack and release | E9 | `PilotFeatures`, `PilotOccurrenceFeatures` | Inside the pilot helper | Yes, pilot on | Rejected for word timing (F1 .673 to .805, but it split 9 of 29 held notes). Used as pilot evidence | Not a general onset detector |
| Continuity and held sounds | E10 | `PilotOccurrences` | Inside the pilot | Yes, pilot on | Timing left unchanged. Pilot evidence | |
| Return to the face's own rest pose | E10 | `ProtokeCharacter` | Face animation | Yes | Adopted | |
| Sound-family classifier | E13 | `PilotModels` | Inside the pilot | Yes, pilot on | Experimental | Families, not letters |
| Interval ranker, open-start repair | E14, E15 | `research/e14`, `research/e15` | None | – | Research only (153 of 459 sounds, 323 proposals) | |
| Second evidence source and state ranking | E16 | `research/e16` | None | – | Research only: "keep existing timing path" | |
| Weak-release recovery, occurrence ownership | E17 | `PilotOccurrences`, `PilotOwnershipModels` | Inside the pilot | Yes, pilot on | Experimental. Protected path 170 of 459 sounds with 388 proposals; the wider set reached 221 | Under half the proposals are right |
| Pitch, voicing, frication, interruption and renewal trajectories | E9–E17 | `PilotPitch`, `PilotFeatures` | The pilot, and the face when the pilot is on | Yes, pilot on | Experimental | Measurements, not recognition |

## Pronunciation and presentation

| Capability | Origin | Source and native code | Production entry | Runs today | Decision and evidence | Limits |
|---|---|---|---|---|---|---|
| Pronunciation lattice | E18 | `PilotPronunciationLattice` | Inside the pilot | Yes, pilot on | Rejected as word timing (481/280). Used to compare routes | English spelling |
| Inspection halo, hierarchical association | E19 | `research/e19` | None | – | Superseded by E20. 456/278 as word timing | |
| Competitive ownership, partial pronunciation, open endpoints | E20 | `PilotCompetingClaims`, `PilotWordOwnership` | Inside the pilot | Yes, pilot on | Experimental. Partial timing for 799 of 1,616 words, 11,420 observations kept | |
| Temporal family evidence | E21 | `PilotPronunciationAnalysis` | Inside the pilot, behind a conservative gate | Yes, pilot on | No adaptation adopted | Weak on nasals and closures |
| Protected additive fusion, sound-to-spelling cuts | E22 | `PilotProtectedPresentation`, `PilotGraphemeMapping` | The pilot's published cuts | Yes, pilot on | Experimental, policy `E22-strict-additive`. 25 of 25 placed edges right with the word given, 15 of 15 on predicted words | Places few edges, by design |
| Native helper on an archived projection | E23 | `NativeAcousticPilot` | – | – | Superseded by E24. The archive is never read by the current path | |
| Fresh native ownership and display | E24 | `protokepilot`, checksum `fbf2e3aa…cba` | "Experimental acoustic pilot" in Media | Yes, when switched on | Experimental, off by default. Parity below | 44.1 or 48 kHz, mix or lead, English spelling. Its weights cannot be distributed (NUS-48E, research only), so it exists on the development Mac only |
| Word, syllable, sound-group and automatic highlighting | E22–E24 | `ProtokeStudio` for prepared projects in native-only mode, otherwise `acoustic_pilot.project`, `performance_timing.presentation` | Sync | Yes | Adopted, with fallback to the next coarser level. Both sides give the same words in all four modes (`scripts/song_oracle.py`) | |

## Word-timing proposals on today's baseline

`scripts/timing_reconciliation.py`, results in `e33/acoustic/timing.json`. Words
that need a fix at 100 ms, on 1,064 development and 662 evaluation references.
Gained and lost edges are counted against today's words in the same column group.
Every archived proposal matched its word.

| | Published dev / eval | Lost edges dev / eval | Displayed dev / eval | Gained edges dev / eval | Lost edges dev / eval |
|---|---:|---:|---:|---:|---:|
| Today | 399 / 242 | – | **358 / 210** | – | – |
| E12 adaptive | 368 / 200 | 21 / 12 | 342 / 193 | 37 / 38 | 19 / 14 |
| E13 selected | 360 / 203 | 3 / 7 | 336 / 186 | 34 / 39 | 3 / 7 |

- Displaying without overlaps recovers 81 correct ends and loses 1.
- E13 still adds 22 and 24 on top of that. It again moves 6 correct evaluation
  starts, against a budget of 1, so it stays rejected. It is the best candidate
  for a later accuracy pass.
- E12 still damages too much.
- There is no separate protected additive method for **word** timing. E22's
  protected fusion works inside words.

## E24 on the current build

| Check | Result |
|---|---|
| Archive: words, roles, display variants | 1,616 / 1,429 / 1,424, all exact |
| Fresh audio, 5 recordings at 44.1 and 48 kHz, lead and mix | 954 occurrences, 106 roles, 111 variants, all exact |
| The same two checks with a helper built from today's source | Exact |
| No words, or unrelated lyrics | All 207 occurrences identical, no word divided |
| Full song (303.6 s) | Identical to E24: 3,649 occurrences, 73 words. 21.7 s, 547 MiB |
| Studio parity (four modes, preview, save, reopen, export) | Failed before this pass's fix. Passes now |

E24 decides on the published word edges, and those are again the measured ones.
The words themselves differ from E24's, because the music pass now runs before
it, so today's counts must not be compared with E24's.

If the **recogniser** mishears a word and no lyrics contradict it, the pilot can
still divide the wrong word: 16 of 23 when unrelated words were given as
recognised. It checks sound order, not whether the word is right.

## The "18 words with sounds"

The E33 figure for Maybe One More came only from the IPA phoneme pass, on the
app's separated vocal. The pilot was switched off and contributed nothing. The
two are now separate lines in every song's Analysis list.

## Stage statuses

`stage_health.py` defines them. Each prepared song lists its stages in Sync under
Analysis. Settings shows what this computer can run.

`succeeded`, `reused`, `disabled`, `kept` (skipped so saved timing stays),
`not-needed`, `fallback`, `model-absent`, `model-incompatible`, `runtime-absent`,
`runtime-incompatible`, `qualification-mismatch`, `failed`.

## Linux (E35)

Speech recognition, the music-lyrics model, the phoneme model and separation also run on Linux, from the same Swift code and
models. Evidence and limits: [E35 report](e35/REPORT.md). The acoustic pilot (E24) stays on macOS and out of every release.

**E36, replacement weights.** Which parts may be released, and why, is in e36/LEDGER.md. `procedural-1` and `real-1` are research candidates only. `real-3` can be chosen on the research branch with `PROTOKE_ACOUSTIC_PROFILE=licensed`; it has its own decision file and seal, is off by default and is not released. It divides words better than the pilot on NUS singers and stays behind it on the songs. The helper can also write syllable-sized units (`--syllables`); they are good on licensed voices, do not help on the songs, and the app does not use them. `real-7a` is kept as a research profile for singing: ahead of `real-3` on the songs (65.6 / 62.3 against 61.4 / 57.5), but it splits more long notes and finds fewer repeats. The context judge of increment 8 is an experiment without a native version. Scores: e36/REPORT.md.

## Private research after the packaged checks

The packaged status above records its original build. E36 kept the original
E24 pilot as a restricted comparator, qualified a separate optional Real-3 profile and retained
Real-6 and Real-7a as research. The syllable experiment has a native path but no adoption.
E37 compares separate acoustic endpoints, overlapping occurrence hypotheses
and uncertain voiced candidates in Python. No application capability or qualified helper changed.

E38 evaluates ownership of overlapping releases across retained endpoint
alternatives, including bidirectional assignment, abstention and independent renewal evidence.

E39 keeps every timing alternative and chooses neighbouring occurrences together. It recovers
more constructed overlaps than E37 and E38 but fails its false-sound or breath gates. Nothing was adopted.

E40 recovers voice and hiss as separate layers from constructed overlaps. It finds far more
overlap edges than E37 against audible times, but failed two of five gates. Nothing was adopted.

E41 gives those layers to E39's joint choice. The chosen settings gain too little and fail; a
stronger one gains 15 points against audible times but costs speech precision and breath. Nothing was adopted.

E43 and E44 line up a known word's sounds inside approximate word edges. On held-out licensed speech 83 % of
syllable cuts fall within 30 ms, against 71 % for the phoneme aligner and 28 % for division by rule. E43 failed one display check
by half a point; E44's confidence passes it. Word edges must not be moved with it.
E47 put it in the Mac app.

E45 cut its evidence to E9, the phoneme recogniser and the small E42 network; `real-3`, E37 and E40 together add under one point there.
E46 tried performed pronunciations and repeats. Nothing was adopted.
E47 runs it natively as **Experimental sound timing**: macOS only, off by default, on a local branch, model not published (an optional download since E50).
Stage name `sounds`. It changes highlighting inside words, never word edges. Two of its parity limits were narrowly missed for a known
reason. In a listening check of 100 chosen words from eight songs, 85 % (confident words) and 92 % (uncertain words) of its shown cuts
were within 30 ms of the listener's mark for the same sound, against 63 % and 74 % for the phoneme aligner. One listener, not a blind test.
E48 then confirmed it on 102 unseen speakers, scored once: 92.0 % of shown cuts within 50 ms on clean speech. Speech only. It cannot run together with the acoustic pilot.

E49 taught a judgement of missing sounds and of each cut (NB Tale module 1, CC0). At as many right cuts as today, 64 % fewer wrong ones on 72 people. At its frozen limit 23 % fewer, but one more held vowel cut in one condition. No visible gain on 100 marked song words, and none where invented sounds replace the dictionary's usual mistakes. **Implemented in Swift, not adopted**; the pinned model file decides, and it is still E47's. Repeated word starts: tried, below the gate, undecided. Adopted: display rules in which sounds never cost a syllable and nothing is too short to see.

E50 scored E47's engine once on Lem, one unseen singer with known sounds: 96.3 % of shown cuts within 50 ms, 68.0 % of possible cuts shown, 0.3 % of 1,143 held vowels cut. **Qualified for that use only**; songs, lyrics and other singers are not covered. The model left the app and became the optional `word-sounds` 1.0.0 in the model store: verified, removable, unpublished. Since E51 words that are not surely English stay whole, and the Mac app brings eSpeak NG.

## E58 · Musical evidence in the app

The director's performance score reads what preparation already made: aligned stems by their names, pitch and beats with their confidence, sections, attacks and tension. Without stems the low and high ends of the mix lead effects as parts of the sound and are never called instruments. Weak beats calm the head. No new listening, model or timing.
