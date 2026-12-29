# Stems and music analysis

Protoke listens to a song's master and, where there are any, to its stems. [Auto Director](automatic-direction.md) turns what it hears into the arrangement. This page covers how to bring stems and what is measured.

The Musical automation presets of earlier versions are retired: Auto Director and the switches and strengths in **Studio → Effects** replace them. A song saved with a preset keeps its look. With Auto Director off, **Studio → Effects → Older musical preset** removes it.

To make a video without lyrics, turn on Auto Director or Motion & light and choose **Prepare Without Recognising Lyrics** in Media.

## Bringing stems

The audio originally added in Media is the export mix. Protoke keeps musical evidence on that audio's timeline and leaves the stems untouched.

- Put matching files beside the master, for example `Song (Drums).wav` and `Song - Bass.wav`, or group them under `Song Stems/`. A title-qualified folder can use names such as `Lead Vocals.wav`, `Backing Vocals.wav`, `Percussion.wav`, `Bass.wav`, `Guitar.wav`, `Piano.wav`, `Keyboards.wav`, `Synth.wav`, `Strings.wav`, `Brass.wav` and `Sound Effects.wav`. These rules also apply to Suno downloads arranged this way.
- For a Stem Forge export, keep its version 1 `*.stemforge.json` inventory and exported stem files beside the exported master. Protoke validates each listed stem and master hash. It understands Stem Forge's vocals, backing vocals, drums, bass, melodic and residual groups. It uses the exported audio collection and works without the Stem Forge app. The full internal projects and their cached analysis are outside this interchange.
- A generic sibling `stems/` folder must be anchored by an identical `Master` or `Reference` audio file in that folder or beside it. Use the manifest below for collections that do not follow the conventions or to resolve duplicate candidates. Protoke reports both matching files if the role is ambiguous.
- **Master only** uses the original mix. **Use supplied stems** and **Automatic** read the supplied collection when available, with master-based control signals as fallback. **Separate vocals and accompaniment** uses installed UVR/MDX-Net or standalone Demucs. **Separate vocals, drums, bass and other** uses installed htdemucs. Separation is local with optional model weights.
- Protoke may use a master frequency band as a substitute for missing bass, or master or accompaniment transients as a substitute for missing percussion. A quiet source has an absolute floor before its activity is amplified.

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
| Frame motion, Shuffle, VHS and Extreme Strobe | Yes, bent as far as FFmpeg bends it. Quiet parts move without the double image of its cross-fade | Original filter graph and preserved controls |
| Auto Director and its effects | Yes | Not drawn |
| Artwork, typography layout and visor structural changes | Prepare a new recipe or coverage asset | Prepare and render again |

The native treatment blends edge light smoothly within the frame. Hue uses shader RGB-axis rotation and a proportional angle, so the colour blend can differ from FFmpeg. Reduced motion uses slow lighting and colour by default. An effect preset does not guarantee photosensitivity safety.

## Evidence, clock and resource boundaries

FFmpeg decodes deterministic mono 24 kHz analysis audio. Feature windows are centred on the original timeline. Standard steps are 20 ms and Detailed steps are 10 ms. Very long recordings use a coarser clock to cap feature allocation. The onset grid, window length and smoother limit event precision. A detected onset can appear slightly early because of its centred window.

The feature cache covers peaks, RMS, smoothed energy, dBFS envelope, dynamics, normalized intensity and activity, shared FFT bands and spectral descriptors, band transients, frication proxy, confidence-gated fundamental frequency for isolated lead or bass, and local rhythm candidates. The envelope is expressed in dBFS. Integrated LUFS remains a separate measurement. Voicing confidence is an autocorrelation score. Pitch is unavailable for master and accompaniment. Rise and release events, sustained energy, quiet intervals and transient/beat candidates have timestamps, strength, confidence and a method. Downbeats, semantic song sections and polyphonic note identities are outside the current detector. Existing recognition and word timing continue on their own acoustically supported lyric evidence. The visor can reuse vocal activity and intensity even when no words are present.

Decoded audio, separated audio, feature vectors (compressed NumPy arrays), events, processed curves, and saved visual settings have separate cache or persistence layers. Changing effects, their strength, the size or the artwork does not invalidate FFT observations. The Settings cache card reports local use and clears recomputable decoded audio, measurements, events and curves. Separated audio and model weights are retained. The Python package's optional `music` extra installs NumPy if the local audio runtime lacks it.

Songs saved with a retired preset carry their routes in the project: a source, a feature or event, a destination and its response. Protoke still draws them as they were saved. Auto Director takes their place when it is on.

Metal applies transforms, brightness/contrast, hue/saturation, soft coloured light, vignette, blur, wave distortion, text/visor colour emphasis and seeded particles in the existing compositor. Particle positions are functions of time and seed. Atlas reuse compares exact prior coverage bytes for slots that keep their placement. Full-frame IOSurfaces still feed VideoToolbox directly at the app boundary. FFmpeg muxes the original master and remains the compatibility renderer. Python keeps preparation, analysis, lyric rendering inputs and orchestration. Windows and Linux share the evidence and scene contracts with their wgpu compositor. Direct presentation, in-playback parameter patches and direct surface encoding remain separate milestones.
