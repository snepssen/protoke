# Character performance and visor rendering

## Clock and ownership

The character director is a one-way consumer of the published word timeline, existing continuous observations, optional qualified E24 trajectory and cuts, musical energy and aligned stem features. It interprets those inputs as animation. The recognition service, timing edit model and evidence qualification have no dependency on the director. A future Auto Director can supply phrase energy and centre of attention through the cue interface while leaving the character's pose and audio clock in this module.

The director prepares poses at 48 Hz on the master grid. Pose selection and interpolation use the absolute composition timestamp. The renderer never advances a simulation or a pseudorandom generator to fill a missing pose. A new performance seed changes gaze, blink and movement variation with cached observations. Preview and export sample the same pose timeline. Existing FFmpeg and wgpu paths consume flat ASS geometry on that clock.

Priority runs from authored viseme overrides through measured phone spans or nearby qualified E24 cuts to ordinary pronunciation, broad voice cues, activity and the exact saved pose. An internal E24 observation can refine a nearby visual transition while the published outer times remain untouched. Rearticulation requires interruption evidence alongside attack and release. A glide or vibrato can vary pitch-driven expression while the current mouth family persists.

| Channel | Representative inputs | Typical response |
| --- | --- | --- |
| Mouth | Authored spans, timed phones, spelling, protected cuts, continuity, frication | Bounded attack and release blend, preset geometry at rest |
| Eyes | Seeded blinks, sustained phrasing, independent offsets | Eased openness on the original outlines |
| Gaze | Seeded phrase-scale phase, pitch lean, movement context | Small independent travel on the same panel |
| Head | Phrase energy, pitch, beat confidence | Separately smoothed yaw, pitch and roll |
| Translation | Slow musical energy, beat phase, transients | Intensity-modulated figure eight and restrained accents |
| LED | Vocal level, impact, observed renewals and music | Separate mouth and eye gains, bounded decay, optional pitch colour |
| Vocal activity | Qualified lead trajectory, shared events or an existing activity track | Separate voice presence envelope |
| Musical energy | Master waveform, band transients, aligned bass and drum envelopes when available | Slower phrase envelope and local accents |

Non-lexical options are interpretations of cues. Low resonance can look hummed, a steady narrow high tone can look whistled, and a pulse train can look laugh-like. A clip with an uncertain voice or stem is still an uncertain source. Settings can disable each interpretation. The existing face dials supply the mouth skew, eyes and contour at every stage.

## Native visor asset

A private composition asset ending in `.visor.json` uses schema `protoke.visor/1`. Its sample rate and frame rate identify the clock. Each pose has yaw, pitch and roll in radians, x/y translation in fractions of face width, mouth and eye illumination, hue, and an index into an interned Matrix mask. Two bits per cell describe mouth and eye coverage. Bounds, rows and columns come from the original Matrix grid. The renderer requires a bounded buffer and samples it directly without an ASS coverage upload per animation frame.

Metal sends one quad with the interpolated parameters and a stable LED buffer. The fragment program casts a perspective ray in visor coordinates, intersects the near ellipsoid surface, and samples the original panel from the intersection's angular coordinates. The near hit supplies occlusion, surface tilt and perspective foreshortening. The illuminated core and falloff have separate terms in cell coordinates. The same geometry scales with output size. The shell can be transparent and has independent reflectivity. Raw standalone Metal frames retain alpha outside the visor. The existing H.264 export is an opaque video format.

Flat Matrix and smooth presentation retain ASS. A curved selection goes through Metal only for Matrix. Portable wgpu and FFmpeg use the flat Matrix fallback. This supports mixed environments without changing the existing composition document version.

## Project and preset schema

Portable project version remains unchanged. Optional settings are `faceVisor` (`flat` or `curved`), `visorPerformance` (profile), `visorSeed`, and `visorControls` (sparse response overrides). Older projects resolve to flat Classic. On reopening, local controls hydrate from the prepared track. Export updates only the selected track's changed controls. No generated mask or cue data belongs in the portable manifest. Saved face presets retain the established `eye`, `mouth`, `sharpness` and `motion` object. Embedded dials have priority. A project that stores only a saved name resolves that preset locally. The E25 capture contains an exact private copy of the user's saved For posting settings.

Authored timed words may supply a private `visemes` list of `{start, end, shape}` rows in seconds within the word. Existing locks and measured-phone handling continue to apply. E25 does not introduce a separate timeline editor for authored visemes.
