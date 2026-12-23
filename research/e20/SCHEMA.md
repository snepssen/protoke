# Protoke research partial timing format 2

The hierarchy uses integer master samples. Every clip retains the original sample rate, excerpt origin and lane. It references the frozen E19 acoustic event table by file digest and clip ID. Resolve event IDs against that whole table, including open, overlapping and unassigned observations. The E20 association layer cannot remove an event.

| Field | Role |
|---|---|
| `publishedWord` | Immutable native start and release samples plus manual-lock flag. Identical in every display mode. |
| `acousticSupport` | Extent of the selected hypotheses' observed candidate intervals. May extend beyond the published word. No clamping or claim that support is a performed word. |
| `phoneticPath.groups` | Ordered expected phonetic groups with observed support, source occurrence IDs, unresolved evidence and independent optional onset and release. A hypothesis can cite several acoustic regions. |
| `phoneticPath.optionalReadings` | Existing reductions, omission, repeated-prefix, repeat and alternative expected sequences. These are pronunciation alternatives. |
| `phoneticPath.optionalOmission` | Proposal from the frozen optional E18 path, with no change to the published lyric. |
| `landmarks` | Proposed onset or release, original sample, direction agreement, family support, published-word containment and ownership status. `accepted` indicates the present research rule for an internal cut. |
| `syllableHypotheses` | Expected group subsets with a nucleus and zero, one or two independently known internal sides. A partial syllable does not have a certified timing span. |
| `presentation` | Renderer-safe monotone regions, with outer published edges and selected observed internal edges. A region can represent multiple unresolved groups. `interpolation` is null. A consumer may show separate visual progress, which never changes the observed timestamps. |
| `resolution` | Complete sound groups, partial sound groups or whole-word fallback under this excerpt's policy. |
| `unassignedEventIds` | Acoustic IDs with no selected E20 word hypothesis. Other candidates remain visible too. |
| `ownership.json` | Association conflicts, possible coarticulation, independent temporal overlap, changes of assignment and bounded competition metrics. Relations describe hypotheses. |

Confidence is dimensional. Event existence and source come from the frozen spelling-independent evidence. Onset and release support are stored independently. Continuity and voicing come from E16 frame traces. Family scores are a vector from the existing classifier. Word association stores path utility, contention and directional support. Specific phonetic identity, glyph mapping, or syllable identity may remain null. These descriptors are uncalibrated. A sharply localised release can have unresolved family or word ownership. A possible repeat can remain unlinked to a letter or syllable.

Each optional display mapping stores expected phone slots, acoustic groups, syllable grouping and optional orthographic/glyph ranges independently. E20 leaves orthographic and glyph mappings null. A consumer with validated mappings can attach a single timed phonetic unit to a digraph or several units to a glyph cluster. Silent letters can retain a glyph destination with no acoustic occurrence. Reduced pronunciations and repeated fragments keep their alternatives without rewriting spelling. The preview uses family labels for sound groups and whole-word text for uncertain stretches.

## Shared evidence for lyrics and visor

The preview compares whole-word highlighting, the complete E19 sound-group rule, and E20 partial regions on one source audio clock. Independent interpretation is preserved. Confidence, pitch and source cues retain the provenance of the original evidence.

| Acoustic behaviour | Evidence available independently of lyrics |
|---|---|
| Humming | Stable pitch and voicing with sustained coherence can support a continuous gesture. No hum classifier was added. |
| Whistling | Tracked pitch and narrow energy distribution can support a pitched gesture. Existing quiet whistle controls can lose F0. |
| Yodelling | Pitch and voicing trajectories can modulate expression inside a shared sustained region. A jump does not alone identify a syllable. |
| Laughter | Activity and transient pulses can support expressive motion without claiming to recognise laughter. |
| Stuttering | Retain renewal times and multiple acoustic occurrences; use optional repeated prefixes when the association supports them. |
| Extended vowel | Coherence and voicing sustain expression as pitch and intensity vary. Unassigned real-sustain restarts remain inspectable. |
| Backing or tail | Keep lane provenance, support and alternative ownership without interpreting them as a new lead word. |
