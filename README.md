# Protoke

[![Tests](https://github.com/snepssen/protoke/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/snepssen/protoke/actions/workflows/tests.yml)

Turn audio and artwork into karaoke or narration videos with word-by-word
lyrics, a beat-reactive equaliser, or an animated protogen visor.
Render in 1920 × 1080 landscape or 1080 × 1920 portrait.

Protoke runs on your own computer. It separates the voice, recognises the words,
times each one and arranges the video, and you can correct or restyle all of it.
The studios for macOS (SwiftUI), Linux (GTK) and Windows (WPF) share one native
engine and need no Python. A browser studio and a command-line renderer, written
in Python, run on all three as well.

![Protoke's studio with a glowing face between frequency bars and a lyric line in the preview, and the Auto Director controls and effects beside it](docs/img/studio-direction.png)

| Studio | Status |
| --- | --- |
| macOS 14 or later | The most tested one, on Apple silicon |
| Linux (preview) | Tested in virtual machines, on Intel/AMD and ARM. Not yet tried on a physical graphics card |
| Windows (preview) | Opens, edits, previews and exports projects on a hosted Windows machine with software graphics. Nobody has used its window by hand yet |

[What works where](research/e35/PARITY.md) · [Stems and music analysis](docs/stems-and-music.md) ·
[Rendering on Mac](docs/native-rendering.md) · [Rendering on Windows and Linux](docs/portable-rendering.md)

[Explore the studio workflow and screenshots](https://snepssen.github.io/protoke/#app).

## Install

On macOS and Linux:

```sh
curl -fsSL https://raw.githubusercontent.com/snepssen/protoke/main/install.sh | sh
```

[The script](install.sh) downloads the newest release, checks it against the
published checksums and puts Protoke in Applications, or in your home folder on
Linux. It never asks for a password. On a Mac it also removes the download mark:
Protoke is signed ad hoc and not notarised by Apple yet, so macOS would refuse to
open it otherwise. If you would rather do that yourself, download the ZIP and
allow Protoke under System Settings, Privacy & Security.

On Windows, download the ZIP from [Releases](https://github.com/snepssen/protoke/releases),
extract all of it and run `Run-Protoke.cmd`. It is not signed, so Windows may warn
you. It needs FFmpeg: `winget install Gyan.FFmpeg`.

The Mac app brings FFmpeg and eSpeak NG. On Linux the script names what is still
missing. Speech models are downloaded from **Settings**, after you confirm.

[Build from source or prepare a release](docs/build-and-release.md)

## Requirements to build it, or for the browser studio

- Python 3.10 or newer, for the browser studio, the command-line renderer and the build scripts.
  The desktop studios do not use it
- macOS 14 or later and Swift 6 to build the native Mac app
- Swift 6, GTK 4.4 or newer, and GStreamer to build the native Linux app
- .NET 10 SDK pinned in [global.json](global.json) to build the native Windows app from source
- ffmpeg built with the `subtitles`/libass filter. On macOS that is
  Homebrew's `ffmpeg-full`: plain `ffmpeg` no longer has libass.
- A transcription engine, or an existing timed JSON file beside each track

`start.sh` (and `start.bat`, `Start Protoke.command`) offers to install
whatever is missing before the app opens, and the default answer is yes.
It never runs `sudo`: on apt, dnf and pacman it prints the ffmpeg command for
you to run. `python3 bootstrap.py` asks again at any time.

Transcription and vocal separation engines are optional when you provide the
prepared assets they produce.

## Setup

```sh
./setup.sh
```

`setup.bat` on Windows. This installs without asking: ffmpeg where no root
is needed, and `.venv` with the portable Parakeet engine. Then it prints which
engines the tool can see. It is optional —
skip it if you already have timed JSON files.

Add `--with-separation` to also install vocal separation, which lets the face
follow singing that has no words in the lyric sheet. It is a separate step
because it pulls PyTorch, around a gigabyte.

## Start

### Linux

Install the native build dependencies, then run this command from the checkout.

```sh
./linux/start.sh
```

The window has four workspaces around one preview: **Media**, **Sync**,
**Studio** and **Export**. Models are downloaded from **Settings**.
[Linux setup and package names](linux/README.md).

### macOS

On macOS 14 or later, double-click `Start Protoke.command` or run
`./start.sh`. The launcher checks the render dependencies, builds the
SwiftUI app and opens `macos/dist/Protoke.app`. Building requires a Swift 6
toolchain. To rebuild with dependencies already installed, run:

```sh
./macos/build.sh --open
```

Add a song in **Media**, with artwork, lyrics or stems if you have them, and
select **Prepare**. Correct words in **Sync** if needed, choose the look in
**Studio** and render in **Export**. The app does all of this itself, without
Python, and uses FFmpeg for sound and Compatibility exports.

[Recognition, optional local acoustic model and export workflow](docs/recognise-lyrics.md).
Build with `PROTOKE_ONNX_LIBRARY` naming the library that `macos/onnxruntime-library.sh`
makes to include native speech recognition, music-aware word timing and
[phoneme inference](docs/phonetic-enhancement.md). Add `PROTOKE_MLX_SWIFT=1` to include
speech recognition on Apple silicon's GPU. It fetches MLX Swift 0.32.3, or uses a
checkout of that release already on this Mac when it names one (with `swift-numerics` beside it).

### Windows

The Windows studio has the same workspaces as the Mac and Linux studios. With
Swift 6.2, Rust 1.91, the .NET 10 SDK and FFmpeg installed, run this from the checkout.

```bat
.\windows\start.bat
```

[Windows setup and workflow](windows/README.md).

### Web studio and command line

Use `start.bat` on Windows or `./start.sh` on Linux for the local web
studio. On macOS, run `./start.sh --browser`.
The command-line renderer runs through `python3 app.py` on all three platforms.

Add individual songs or a folder. The studio finds matching artwork and
lyrics beside each audio file. Punctuation and case can differ, so
`A04 Red Aura.wav` pairs with `A04 - Red Aura.png` and `A04 - Red Aura.md`.
Choose fallback artwork for songs that share a background.

Suno-style Markdown is cleaned for display without modifying the source file:
the title, bracketed arrangement directions, Suno style tags, negative tags,
Markdown decoration, and display-hostile punctuation are omitted. Lyrics render
in stable reading pages so fast phrases remain visible while the current word is
highlighted. The UI controls whether each page contains one to five lines,
places it in the lower third or centre, and previews the selected font,
character capacity, spacing, and colours. Portrait renders use a conservative
mobile-safe lyric position and add `-short` to the filename so they can sit
beside the landscape render.

## Transcription engines

This section is about the browser studio and the command line. The desktop studios
bring their own recognisers. `transcribe.probe()` reports which engines are installed. **Settings** shows which engine **Automatic** will use
on your machine. Existing transcripts can be reused on any platform.

| Engine | `--engine` | Platforms | Install |
| --- | --- | --- | --- |
| Parakeet (MLX) | `mlx-parakeet` | Apple silicon | In Mac apps built with `PROTOKE_MLX_SWIFT`, or `pip install parakeet-mlx` |
| Parakeet (ONNX) | `onnx-parakeet` | Windows, Linux, macOS · x86 and Arm | `pip install 'onnx-asr[cpu,hub]'` |
| MacWhisper | `macwhisper` | macOS, needs MacWhisper Pro | MacWhisper → Settings → Advanced → Command-Line Tool |
| Whisper | `faster-whisper` | Windows, Linux, macOS | `pip install faster-whisper` |

**Parakeet (ONNX) is the portable default.** It runs NVIDIA's
`parakeet-tdt-0.6b-v2` through ONNX Runtime and uses CUDA, DirectML or ROCm
when one is present, falling back to CPU. On macOS the ONNX engine deliberately
uses the CPU provider: CoreML expands this partly-supported 0.6B graph while
compiling it and can exhaust unified memory. The original full-precision model
is retained because quantization can shift the word boundaries that drive the
face's visemes and between-line head motion. Automatic still chooses the faster
MLX engine first on Apple silicon. Weights are about 2.5 GB. In the Mac app
they are downloaded once from **Settings**, after you confirm. Elsewhere they
download from Hugging Face on first use and are cached afterwards.

Long tracks are decoded to mono and split at their quietest points before
transcription, so peak memory stays flat regardless of track length and
progress can be reported. Cuts never land in the middle of a sung word.

List what this machine can run:

```sh
python3 app.py --engines
```

MacWhisper remains supported but is no longer required: existing `mw` setups
keep working, and an already-transcribed session is still read from
MacWhisper's database when one matches the track.

Timed JSON is searched beside the audio as `<song>.words.json` and then
`<song>.json`. Accepted formats are documented in `lyrics_engine.py`.

## The face

An optional protogen-style visor face is drawn over the artwork and under the
lyrics. It blinks on its own, mouths the words as they are sung, and reacts to
the shape of the performance.

A protogen's face is a dark visor carrying two lit elements: **the eyes and the
mouth. Nothing else** — no nose, no iris, no detail inside the eye. The
hardware the fursuit builders use makes that literal: the open-source
[flexOS](https://github.com/OpenSourceProtogenCollection/flexOS) firmware
drives `visorEyes` and `visorMouth` as two separate LED panels, and there is no
third one. Its proportions informed these: the eyes sit well outboard, and the
mouth is about as wide as the eyes are far apart.

The face is vector geometry emitted as a second ASS subtitle track, so it needs
no image sequence and no extra dependency — the same libass that draws the
lyrics draws the face.

### One face, on dials

Every eye and every mouth is the same shape with its dials in a different
position — not a menu of outlines to pick from. That is the whole point: a face
assembled by swapping between fixed shapes can never be half way between two of
them, and never being between anything is what makes such a face read as pieces
stuck to a background rather than as a face.

[ProtoTracer](https://github.com/coelacant1/ProtoTracer), which drives some of
the larger visor builds, reaches the same conclusion from the other end: it
holds a mesh plus morph targets — anger, doubt, surprise, the visemes, blink —
each with an independent weight, and the face at any instant is the base plus
every weighted target. Nothing there picks an expression either.

The eye dials are `openness`, `bow`, `slant`, `hook`, `roundness` and `weight`;
the mouth's are `width`, `aperture`, `curve`, `skew`, `jag` and `weight`; and
the face carries a `sharpness` of its own.
**`hook`** is the one that matters most — the outer end of the eye curling down
into a point is what makes a visor eye read as a visor eye rather than an
eyebrow. **`roundness`** carries the same outline all the way to a filled oval,
so a sharp wedge and `o_o` are one object at two settings.

**`sharpness`** straightens every curve towards its control polygon: at 1.0 the
arcs become straight runs meeting at hard corners, and an open mouth becomes a
diamond rather than an ellipse. It belongs to the face rather than to either
feature because it is a quality of the whole expression.

That is what `sharp` is built from. Anger is directness, and directness draws
as straight edges and hard angles — not as tighter curves. It also **holds
still**: an expression carries a motion multiplier as well as a shape, and
`sharp` moves at 0.22 of normal, because a scowl that bobs along to the music
stops being a scowl. Measured on a render, 31.8 px of head travel becomes
7.0 px and 3.32° of tilt becomes 0.73°.

| `--face-expression` | Reads as | |
| --- | --- | --- |
| `visor` (default) | `◤‿◥` | hooked eyes, smirk |
| `grin` | `◤w◥` | hooked eyes, zigzag grin |
| `hooked` | `︿﹀` | thin hooked crescents |
| `sharp` | `▶~◀` | downward slant |
| `smug` | `¬‿¬` | half-lidded |
| `content` | `^_^` | |
| `happy` | `^w^` | |
| `wide` | `o_o` | |
| `sleepy` | `-_-` | |
| `delighted` | `^o^` | |
| `curious` | `owo` | |

### Blinking

`--blink-every` sets the average seconds between blinks, and the range that
matters is wide: **rested eyes go about ten seconds; an awake, talking person
is nearer four or five.** The default is 5, because a face on screen that
rarely blinks reads as switched off.

Intervals are drawn skewed rather than evenly — real blinking clusters, with
occasional long gaps, and evenly spaced blinks are conspicuously metronomic —
and about one in five arrives as a pair, which is the other thing whose
absence reads as mechanical. A double counts as one blink when the rate is
measured, because that is how the eye reads it.

The first blink is placed early and within a bounded window rather than left
to the skewed draw, so a short clip does not open on ten seconds of unblinking
stare.

Eyes do not react to the music.

### The face editor

In the Mac studio, open **Look → Face & Audio → Edit Face**.
Choose an expression and preview its placement, size and glow over the
selected song's artwork. **Advanced shape** opens the eye, mouth and contour
dials. Use **Save Face Preset** to reuse a shape and its head motion.

The preview uses the renderer's face geometry. **Render Preview** in Sync
also includes the song audio, lyrics and selected motion effects.

Saved faces live in the user configuration directory — `face-presets.json`,
alongside the app's other settings. The renderer clamps each dial to its
supported range.

### Solid or matrix

`--face-style matrix` samples the same outlines onto a lit-cell grid, the way
an LED visor shows them, with `--face-columns` setting how coarse it is. One
face definition, two ways of showing it — the dots are not separate artwork.

Filling is done by scanline rather than by testing every cell: a face is a few
hundred edges and a grid is a few hundred cells, and at twenty-four poses a
second the difference is what makes a render take an hour. Matrix style writes
a heavier subtitle track — roughly 9 MB against 4 MB for a four-minute song at
32 columns — because a grid of dots is more geometry than the curves it
samples.

### The muzzle

The face is laid out as though it sits on a helmet with a snout, because that
is what it is drawn on. The mouth is **narrower than the eyes are far apart**
and sits below them, where a muzzle would put it — not centred on a flat
panel.

It is also further **forward**, and that is what stops the face reading as a
sticker being slid around the frame: when the head moves, the mouth swings
about 1.7 times as far as the eyes do. Measured on a render at exaggerated
amplitude, the eyes travel 157px while the mouth travels 300px.

### Head movement

The face is treated as though mounted on a head you cannot see: it bobs, sways
and tilts, and moves more freely between sung phrases than during them.

The bob follows the beat — but only when there **is** a beat. Narration, free
time and ambient beds have none, every candidate tempo scores about the same,
and a head nodding to a tempo nobody can hear looks worse than a still one. So
the tempo estimate also returns a confidence, and below a threshold the bob
fades out and the face breathes on a slow cycle instead. Measured: a song
scores 2.88, spoken narration 0.27.

Where there is a beat, the bob needs its **phase** as well as its rate, or the
head nods precisely between the beats. Both come from the track's onsets;
`--bpm` overrides the rate.

Displacements are fractions of the face's own width, so movement scales with
the face. `--face-motion 0` holds it still; `2` doubles it.

### Mouth

Mouth shapes come from spelling: each word is split into the articulations you
can actually see — vowel groups plus consonants like `m`, `f` and `w` — and the
word's duration is shared between them. One parametric mouth is reshaped by
each articulation, so every shape lies on a continuum with every other and the
mouth is interpolated between them rather than cut.

What happens between words depends on the gap:

- **inside a phrase** (under 0.4 s) the mouth travels straight on to the next
  shape without closing, because a mouth that returns home between every word
  looks like it is chewing;
- **between phrases** it closes to a ready position and starts forming the
  next shape before the sound arrives, the way a real mouth anticipates;
- **after three seconds** with nothing to sing it settles back to the resting
  expression and the idle bob takes over. That handover is a morph between
  outlines, not a cut.

The mouth is **solid, never an outline**. Drawn as a ring it has to put a hole
inside itself, and that ring thins towards nothing as the mouth closes — it
reads as fragile and disappears at small sizes. Filled, it grows from a stroke
of fixed thickness into a filled lens, so there is no width at which it stops
reading. It is also what the LED panels actually display.

### Wordless singing

A yodel, a held "ahh" or a scat run has no words in the lyric sheet, so a mouth
driven only by the sheet sits shut through all of it.

The signal is not raw volume. A voice fluctuates at roughly syllable rate, two
to ten times a second, whether or not it is forming words, while instruments
sustain or land on the beat. Measuring how strongly the level modulates in that
band separates singing from backing. Where the sheet is silent but that signal
is strong, the mouth opens with the level and narrows as the voice jumps
register.

**An isolated vocal makes this exact**, and there are two ways to get one.

If a stem already sits beside the track — `<song>_(Vocals).wav`, as UVR5 and
friends name it — it is used as-is.

Otherwise the tool can separate the voice itself, if a separator is installed:

```sh
pip install "audio-separator[cpu]" audioread
python3 app.py --separators
```

That one package runs the UVR models, and the quality setting picks between
them:

| `--separation-quality` | Model | Trade |
| --- | --- | --- |
| `fast` (default) | Demucs `htdemucs` | Quick; leaves some backing in the vocal |
| `smooth` | MDX-Net `UVR-MDX-NET-Inst_HQ_3` | Slower; cleaner separation |

**`fast` is the right default here**, and not as a compromise: the face only
needs to know where the voice is and how loud it is. Backing leaking into the
vocal does not move the mouth differently. `smooth` exists for when the
isolated vocal is wanted for something fussier.

Separation is cached under the user cache directory and keyed on the track's
identity, so re-rendering the same song in another colour does not pay for it
again. `--keep-vocal-stem` also writes the vocal beside the track, where it is
found directly from then on and can be used by other tools.

Vocal separation is enabled by default when a separator is available. Model
weights are downloaded on first use and cached. The full-mix estimate is
available when separation is off or unavailable.

Without any of it the estimate is honest but imperfect: on a busy mix it will
occasionally mistake an instrument for a singer. `--no-separate-vocals` keeps
the estimate; `--no-face-vocals` turns the whole feature off.

### Controls

- **Colour** follows the sung-word colour unless you set it separately.
- **Resting expression**, **placement** (upper, centre, lower), and **size** as
  a share of the frame.
- **Follow vocal audio** drives the mouth through lyrics with uncertain timing
  and through wordless singing. The affected lyrics stay visible without
  per-word highlighting. Highlights and spelling-based mouth shapes resume
  at the next reliably timed word.
- **Neon bloom** toggles off, and **head movement** scales from held still to
  lively.
- The face **replaces the waveform equaliser** — selecting it turns the bars
  off, since the face carries the motion they used to.
- It layers over Still, Ambient and Party Hard alike, and keeps its own colour
  through Party Hard's beat-stepped hue changes.

## Motion and light

- **Lyric treatment** includes Christmas, Halloween, Spring, Summer, Autumn,
  Winter, and Rave palettes. Enable **Randomise active line colour** to vary
  the active line within the palette while keeping the sung-word colour fixed.
- **Motion & light** has independent controls for frame motion, edge lighting,
  and hue shifts. Set the speed and strength of each. Leave Beat tempo on
  Auto to follow tempo changes or set 40–240 BPM while the audio supplies
  the beat offset.
- **Frame motion** includes Beat bounce, Centre pulse, Gradient bloom, Outward
  crest, Slow roll, Travelling wave, Edge stretch, and VHS slip. Choose one
  or use **Shuffle** and tick the effects to include. Shuffle blends motions
  over two beats. The crest travels through the whole frame with a soft
  gradient, and a selected VHS slip plays once when there is a usable beat.
- The app shows all of them in the live preview and exports them with the graphics
  card. With **Auto Director** on, **Motion & light** is a switch of its own.

The **Extreme strobe** switch adds
beat-aligned full-frame flashes, RGB channel separation, and, with the equaliser
on, a wash in the colours of the spectrum. You can turn it on at any time. It is
off by default and carries an in-app photosensitivity warning because the
result can trigger seizures. Any published output using it should include a
prominent photosensitivity warning.

The equaliser starts with bass at the centre, mirrored toward the edges.
Logarithmic bands are balanced individually to keep mids and highs visible.
The palette gives bass, melody, vocals, quiet bars and peaks their own
colours. Peaks use the sung-word accent. The voice colour follows an isolated
vocal when available and uses the vocal frequency range otherwise. Between
lyric phrases, each detected beat sends a pulse from the centre of the
mirrored equaliser toward both edges. Edge lighting adds moving perimeter
strands and beat ripples. The artwork effects ease back in quiet sections.
Bottom, right side and Off remain available. A face-enabled track uses the
face in place of the equaliser.

**Stats** shows locally recorded frame choices, effects shown, and frequently
used looks. Save a look as a named preset and apply it to a new render.
Only completed exports count toward the statistics.

## Studio workflow

The composition preview and its transport stay in place in every workspace.

1. **Media** takes songs, stems and saved projects. Artwork and lyrics with the
   song's name are found beside it, marked **found**, and can be replaced or taken
   away. **Prepare** separates the voice, recognises and times the words, and
   analyses music and artwork. Finished stages are kept, so preparing again only
   repeats what changed.
2. **Sync** puts waveform, playhead and words on one timeline. Drag a word, trim
   an edge or type its times. The side panel lists uncertain words, and says
   which analysis stages ran and which did not.
3. **Studio** sets the look: composition, lyrics, Auto Director, character and
   effects. Changes show in the preview and never repeat the analysis. Each song
   keeps its own look.
4. **Export** renders the queue, beside each song or into a folder you choose.
   Existing videos are only replaced after you choose so, and a song can be
   exported again after a change. Stop and continue at any time, or save everything as a portable
   project that opens on another computer.

The browser studio follows the older Files, Look, Sync and Review stages.

### Adding songs and stems

**Add Song / Stems** asks two things: whether the files are a **single song** or a
**batch**, and whether you bring a **master** or **your own stems**.

- **Stems of one song** become one song, never one song each. Protoke reads the
  parts from the file names, and you can correct any of them. A lead vocal stem is
  used as it is, so nothing is separated again.
- **With a master**, its clock counts. Stems are compared with it and lined up when
  they start early or late. Without one, Protoke mixes the stems into a master.
- **A batch of stems** is grouped into songs by folder and name. When the groups are
  not clear, Protoke asks before it adds anything.
- **Add Artwork** and **Add Lyrics** are separate. When several files match a song,
  you choose; nothing is guessed.

### Auto Director

The director plays your song like a stage show. Behind a character it hands over
between **Silk**, long ribbons that each follow one instrument, and **Relay**, two banks
of frequency bars. Choose one of them yourself, or leave it on **Automatic**. The
character's head moves on the beat in a figure eight, sways or nods. Over artwork,
lamps and windows in the picture light up with the voice, and a night sky answers when
the music changes.

Profiles set the manner, from **Precision Karaoke**, which hardly moves, to
**Party Hard**. Quiet parts stay calm and drops open up.

![The same moment of a song in both looks: long glowing ribbons in Silk, tall frequency bars on both sides of the face in Relay](docs/img/director-looks.jpg)

Everything about it is in **Studio › Effects**. Each effect has its own switch, and opens
to show its strength. **Bars** also sets how high, where and how far they reach, and what
each side listens to. **Absurdity** takes all of it past good taste: the picture bends,
figures wobble, and bars and ribbons overreach.

Artwork always fills its frame, and its lettering is never bent or moved. Songs saved
earlier keep their arrangement until you press **Regenerate**.

### Fixed Focus lyrics

**Studio › Look › Display** has two ways to show lyrics. **Lines** shows whole
lines with the sung word highlighted. **Fixed Focus** keeps the sung word in one
place, so the eyes can rest there: each word replaces the last at the same spot.

![Fixed Focus in the studio: the sung word stands in its own box, with the next three words smaller to its right](docs/img/studio-focus.png)

- **Two boxes on one line.** The sung text has a box of its own, and the upcoming
  text starts after it. Neither moves when words are longer or shorter. The longest
  word of the song has to fit the first box, so a wider box allows larger text.
- **Upcoming text** is off, or shows one to five segments or words, to the right or
  below, in a row or a stack. It has its own size, opacity, spacing and colour.
- **Place both** by dragging them in the preview, or with the sliders. Places are
  shares of the picture, so they hold in every video size.
- **Highlighting** works as in Lines: by word, syllable, sound or automatically.
  Text shows only while it is sung. **Linger** keeps it a little longer and never
  delays the next word.
- **Effects** still light the text with the music. Those that would move it change
  its glow instead.

Songs saved before Fixed Focus open in Lines, as they were.

## Correct lyrics

In the desktop studios, supplied lyrics own the words: every one of them is shown as
you wrote it, and recognition only decides when. **Sync** says how many words were
heard differently, could not be timed, or were heard but are not in the lyrics.
Words without a time stay readable and are not highlighted.

An optional `.rtf`, `.txt`, or `.md` sheet can replace transcription mistakes
while retaining word timing. Separate tracks with a line of three or more
underscores or hyphens; put the track title first and its lyrics below it.
Titles are matched to filenames after normalizing punctuation, case, and a
leading track number.

## Headless render

```sh
python3 app.py --render \
  --audio song.wav --json song.words.json \
  --format portrait --lines 3 --lyric-position center \
  --visual ambient --waveform bottom --out song-short.mp4
```

Omit `--format portrait` (or pass `--format landscape`) for a 1920x1080 video.
If no matching image sits beside the audio, pass `--cover cover.jpg`.
For Party Hard, pass `--visual party`; optionally add `--bpm 128`. Add
`--extreme` only for the explicitly warned high-intensity treatment.
Pass `--engine onnx-parakeet` to pin a transcriber instead of choosing
automatically.

With the face:

```sh
python3 app.py --render --audio song.wav --out song.mp4 \
  --face --face-expression '^w^' --face-placement upper --face-scale 0.62
```

`--face-color` is optional; without it the face follows the sung-word colour.
`--face-expression` takes any of `¬‿¬ ^_^ ^w^ o_o -_- ^o^ owo`,
`--face-style matrix` draws it as an LED grid, `--face-motion` scales the head
movement, `--no-face-glow` strips the bloom, and `--no-face-vocals` disables
audio-driven mouth movement between timed lyrics.

Convert the simple MacWhisper word-list form to SRT with:

```sh
python3 json_to_srt.py transcript.json output.srt
```

Generated corrected JSON, ASS subtitles, and video files are intentionally
ignored by Git.

## The wider workshop

Protoke is one of four local-first projects:

- [Gateway Forge](https://snepssen.github.io/gateway-forge/) — guided-session
  authoring and an experience journal.
- [Voice Forge](https://snepssen.github.io/voice-forge/) — measured Piper
  speech, pronunciation, and export.
- [Protoke](https://snepssen.github.io/protoke/) — this project.
- [tools-core](https://snepssen.github.io/tools-core/) — the field utilities
  behind the larger applications.
