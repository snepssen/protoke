# Musical automation

In the macOS studio, add an audio file and open **Look → Motion & Light → Musical automation**. Choose a preset and leave **Stem sources** on **Automatic** to discover supplied material. Use **Recognise Lyrics** to include karaoke, or **Prepare Without Lyrics** for an instrumental video or a wordless vocal performance. Enable the face for the latter. In Sync, **Render Preview** opens the same Metal compositor used for native export. Intensity is live while the song plays or the preview is paused. On Windows and Linux use Look → Music for preparation and open Render Preview for a GPU-rendered proof. [Portable rendering](portable-rendering.md)

| Preset | Main visual emphasis |
| --- | --- |
| Minimal | Slow changes in artwork exposure, with gentle vocal emphasis |
| Cinematic | Ambient drift, anticipatory bass movement, and restrained lighting and particles |
| Electronic | Drum impacts, bass distortion, high-frequency spark emission, and vocal emphasis |
| Industrial | Transient-driven contrast, mechanical impact and bass movement |
| Winter | Falling particles, soft movement and gentle warmth |
| Expressive vocalist | Voice-driven visor intensity and sustained energy on the lyric layer |
| Instrumental | Bass anticipation, percussion and melodic lighting |
| Reduced motion | Mostly static framing with slower, smaller colour changes |

Open **Edit Modulation** in the preview to inspect sources, raw and processed curves, and events. Add or remove routes and use **Apply to Preview** to hear and see the result at the current playback position. **Save with Song** creates a content-bound `<track>.visual.json` beside the audio. The next queue restores it when you reimport the track. Use the toggle in Look to choose whether saved automation takes precedence. **Save Preset** stores a reusable look in Stats. **Reset Routes** reloads the built-in routes. Named presets with custom source IDs work best on projects that use the same IDs. The editor reports absent sources and unsupported features. The global control scales musical routes. Independent legacy edge-light and hue controls remain in Motion & Light.

## Bringing stems

The audio originally selected in Files is the export mix. Protoke keeps musical evidence on that audio's timeline and leaves the stems untouched.

- Put matching files beside the master, for example `Song (Drums).wav` and `Song - Bass.wav`, or group them under `Song Stems/`. A title-qualified folder can use names such as `Lead Vocals.wav`, `Backing Vocals.wav`, `Percussion.wav`, `Bass.wav`, `Guitar.wav`, `Piano.wav`, `Keyboards.wav`, `Synth.wav`, `Strings.wav`, `Brass.wav` and `Sound Effects.wav`. These rules also apply to Suno downloads arranged this way.
- For a Stem Forge export, keep its version 1 `*.stemforge.json` inventory and exported stem files beside the exported master. Protoke validates each listed stem and master hash. It understands Stem Forge's vocals, backing vocals, drums, bass, melodic and residual groups. It uses the exported audio collection and works without the Stem Forge app. The full internal projects and their cached analysis are outside this interchange.
- A generic sibling `stems/` folder must be anchored by an identical `Master` or `Reference` audio file in that folder or beside it. Use the manifest below for collections that do not follow the conventions or to resolve duplicate candidates. Protoke reports both matching files if the role is ambiguous.
- **Master only** uses the original mix. **Use supplied stems** and **Automatic** read the supplied collection when available, with master-based control signals as fallback. **Separate vocals and accompaniment** uses installed UVR/MDX-Net or standalone Demucs. **Separate vocals, drums, bass and other** uses installed htdemucs. Separation is local with optional model weights. Existing karaoke with automation Off keeps its previous vocal-separation preference.
- A route may use a master frequency band as a substitute for missing bass, or master or accompaniment transients as a substitute for missing percussion. The curve inspector names the actual source. A quiet source has an absolute floor before its activity is amplified.

### Portable stem manifest

Name the optional file `Song.stems.json`. Use a SHA-256 of the master file. Stem paths are relative to the manifest directory and must stay within that directory tree. Optional `sha256` fields verify each stem. Categories can be extended with lowercase, hyphenated role names.

```json
{
  "version": 1,
  "masterSHA256": "<64 lowercase hexadecimal digits>",
  "stems": [
    {"id": "kick", "role": "drums", "path": "Stems/Kick.wav"},
    {"id": "choir", "role": "backing-vocals", "path": "Stems/Choir.wav", "offsetUs": 125000},
    {"id": "riser", "role": "sound-design", "path": "Stems/Riser.wav", "offsetUs": -60000}
  ]
}
```

A positive offset places source sample zero later on the master. A negative offset gives it a preroll. Explicit offsets and deliberate short or padded sources are accepted when some audio overlaps the master. Discovered files are checked for readable streams, supported channel count and sample rate, close duration and matching encoded time origin. Similar lengths alone cannot verify internal drift or a mid-song splice. Use an aligned export if a stem was independently edited. Protoke preserves offsets and source silence. The analyser never shifts sources to maximise correlation.

## Render capabilities

| Capability | Native Metal | FFmpeg Compatibility |
| --- | --- | --- |
| Artwork and still treatments, lyrics, equaliser, visor | Yes | Yes |
| Ambient drift | Continuous composition-time scale, pan, colour and edge falloff | Original zoompan, brightness and line-based falloff |
| Independent edge lighting and hue shifts | Shares the existing audio timeline and separate speed and strength controls | Original filter graph |
| Selected frame warps, Shuffle of legacy warps, VHS and Extreme Strobe | Automatic uses Compatibility for these looks | Original filter graph and preserved controls |
| Musical presets or custom matrix | Yes | Reports that the composition requires Native GPU |
| Live preview intensity and matrix changes | Updates parameters or route curves with the same player and resources | A new rendered excerpt |
| Artwork, typography layout and visor structural changes | Prepare a new recipe or coverage asset | Prepare and render again |

The native treatment blends edge light smoothly within the frame. Hue uses shader RGB-axis rotation and a proportional angle, so the colour blend can differ from FFmpeg. Reduced motion uses slow lighting and colour by default. An effect preset does not guarantee photosensitivity safety.

## Evidence, clock and resource boundaries

FFmpeg decodes deterministic mono 24 kHz analysis audio. Feature windows are centred on the original timeline. Standard steps are 20 ms and Detailed steps are 10 ms. Very long recordings use a coarser clock to cap feature allocation. The onset grid, window length and smoother limit event precision. A detected onset can appear slightly early because of its centred window.

The feature cache covers peaks, RMS, smoothed energy, dBFS envelope, dynamics, normalized intensity and activity, shared FFT bands and spectral descriptors, band transients, frication proxy, confidence-gated fundamental frequency for isolated lead or bass, and local rhythm candidates. The envelope is expressed in dBFS. Integrated LUFS remains a separate measurement. Voicing confidence is an autocorrelation score. Pitch is unavailable for master and accompaniment. Rise and release events, sustained energy, quiet intervals and transient/beat candidates have timestamps, strength, confidence and a method. Downbeats, semantic song sections and polyphonic note identities are outside the current detector. Existing recognition and word timing continue on their own acoustically supported lyric evidence. The visor can reuse vocal activity and intensity even when no words are present.

Decoded audio, separated audio, feature vectors (compressed NumPy arrays), events, processed curves, and saved visual settings have separate cache or persistence layers. Starting a new preset, resizing, changing the artwork or changing intensity throughout playback does not invalidate FFT observations. The Settings cache card reports local use and clears recomputable decoded audio, measurements, events and curves. Separated audio and model weights are retained. The Python package's optional `music` extra installs NumPy if the local audio runtime lacks it.

A route selects a real source ID or a preset role, a feature or event, and a destination. Routes can shape input and output ranges, threshold, polarity, smoothing, attack/release, event hold, gain/bias, response, slew, hysteresis, gating and priority. The advanced UI exposes the common controls. The portable route document also supports custom response points and cross-source gating. Negative route offsets start events in advance. Positive offsets delay them. Events outside the composition are clipped, and no route writes to lyric timestamps. Curves are compact linear segments sampled by the rational composition clock. Combination is in ascending priority and document order for ties. Destination ranges and particle count are bounded.

Metal applies transforms, brightness/contrast, hue/saturation, soft coloured light, vignette, blur, wave distortion, text/visor colour emphasis and seeded particles in the existing compositor. Particle positions are functions of time and seed. Atlas reuse compares exact prior coverage bytes for slots that keep their placement. Full-frame IOSurfaces still feed VideoToolbox directly at the app boundary. FFmpeg muxes the original master and remains the compatibility renderer. Python keeps preparation, analysis, lyric rendering inputs and orchestration. Windows and Linux share the evidence and scene contracts with their wgpu compositor. Direct presentation, in-playback parameter patches and direct surface encoding remain separate milestones.
