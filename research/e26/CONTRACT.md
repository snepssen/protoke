# Scene and automation contract

## Clock and ownership

| Contract | Clock and fields |
|---|---|
| `protoke.director-input/1` | Master-relative, with registered media identities, available stem roles and offsets, an analysis hash, pitch provenance and phrase counts. Runtime structure channels are sampled every 50 ms. |
| `protoke.music-structure/1`, revision 2 | Shared grid, duration, time-stamped beat and transition events, confidence, aligned activity, section sequence, novelty, repeated-label candidates and named arrangement signals. Public structure times are seconds. |
| `protoke.scene-plan/2` | Song seed, format, profile, three axes, comfort and artwork settings, layout rectangles in normalised coordinates, scene roles, transitions, budgets, typography decisions and character intent. Scene start and end are master-relative seconds. The version field identifies the first revision of schema 2. |
| `protoke.director-snapshot/1` | Input key, scene plan and JSON-safe structure with its control channels. Stored in the project as an immutable asset. |
| `protoke.composition/1` | Existing layer and automation recipe. Control and curve times are integer master microseconds. The compositor selects frames from the existing rational frame-rate clock. |

A frozen scene plan supports repeatable forward, reverse and random access. None of the procedural assets or curves depends on previous playback state. At export, the service compiles from the same plan and current prepared lyric presentation. The project key includes content identities, aligned stem roles and offsets, a digest of the word clock and selected visual controls. The project stores the actual plan choices and visual control channels so media can be relocated without depending on paths or a random rerun. Restart or incoming incompatible input can rebuild a plan with the saved controls.

## Assignments and limits

- Structure supplies scene energy, changes and camera role. The scene envelope gates camera, texture and particle activity. Repeated labels can share motifs.
- Beat or downbeat supplies upper-bounded light accents, with an explicit minimum retrigger interval. Drums modulate particle emission when the layout allows it. Bass modulates motif glow. Backing or a sustained instrument stem may modulate supporting light or atmosphere. Without stems, master proxies drive only the compatible routes.
- Unlabelled vocal activity, frication and renewal can brighten the procedural abstract mark. These signals do not create lyric cues.
- Voiced pitch modulates lyric vertical offset up to 0.8% of frame height in Subtle or 1.6% in Expressive before scene and voicing weights. Off and Reduced Motion disable that route. Rapid reading disables pitch movement for that scene. Subtitle word and group cut points stay on the supplied timing path.
- Stationary artwork and the restoration layer share their exact transform. Image depth is produced only by a translated safe patch, bounded by 0.52% of art width and 0.32% of art height before scene and intensity weights. Full-frame distortion is excluded in E26. The original source stays behind the patch. Separately reserved layout regions keep the character and lyrics clear of cover details.
- Character intent is smoothly sampled around scene changes and feeds the existing performer. Mouth geometry and articulation time remain the responsibility of E25 and the active timing projection.

Reduced Motion disables director camera movement, motif rotation and beat scaling, depth translation, pitch movement and particles. E25 face performance retains its own Reduced Motion setting. Reduced Flashing uses an accent cap of 1.65 Hz and a per-route exposure ceiling of 0.06. The normal director settings allow an accent cap of 3 Hz and larger accents. Encoded luminance still needs validation under a photosensitivity standard.
