# E21 evidence and display mapping

E21 inherits the [E20 partial pronunciation contract](../e20/SCHEMA.md). Time is an integer master sample paired with the original sample rate, source recording, lane and its registered provenance. The published word interval and lock flag are authoritative. An acoustic occurrence carries its observed support and independent onset and release hypotheses. Segmentation, word ownership, pronunciation and display associations can each be unresolved.

## Evidence layers

| Layer | Fields and interpretation |
|---|---|
| Observation | Stable occurrence reference, source and lane, integer sample span, activity, pitch/voicing, spectral-band summaries and separate attack and release candidates. Preserve independent candidates even when unused by text. |
| Temporal descriptors | In `traces/*.npz`, `samples` is the input evidence grid. `pitchStep` is a semitone change across the neighbourhood, with NaN for unavailable pitch. `levelChange` and `dip` are in dB. `shapeMovement` measures centred mel-band envelope variation. `harmonicMovement` uses pitch-relative bands and depends on harmonic tracking quality. `continuity`, `renewal`, `frication`, `attack` and `release` are model or signal cues. `voicing` records tracked periodic activity. |
| Identity hypothesis | Literal observation when supplied, broad class alternatives, possible recurring pattern or unknown. Track explicit uncertainty, confidence margin and model version. Optional local exemplar references carry sample supports, same-lane checks and register. Missed evidence remains nullable. |
| Pronunciation sequence | Word-scoped competing sound group paths with included, omitted, reduced, repeated, elongated or unresolved groups. Path utility and forward/backward agreement stay distinct from geometry and each edge’s own localisation. Multiple independently supported occurrences may share a span. |
| Syllable association | Adjacency and structure hypotheses over pronunciation groups. A whole pronunciation or syllable may be unresolved with some observed internal edges. |
| Orthographic association | Proposed many-to-many link from pronunciation groups or syllables to authored grapheme clusters. This relationship needs a text/language-specific confidence and an explicit unresolved state. |
| Presentation | Group authored display glyphs after grapheme mapping and shaping. The presentation interval starts and ends at accepted observed edges or the authoritative word edges. An unresolved block can combine several glyphs. Optional visual interpolation lives only downstream in presentation. |

The trace windows in `continuity.json` have their declared start and end in seconds and local sample offsets in the grid. `identity.json` supplies both local `bounds` and `master` for reviewed spans. `internal.json` uses the listed NUS excerpt-local rate and sample bounds for reference, prediction and each ablation. The excerpts themselves are registered by recording and offset. For JSON, unavailable values are `null`. Evidence confidence, classification confidence, accepted edge eligibility and probability calibration have distinct meanings.

`rank-model.json` stores the coefficients for onset first, then release. Compute a dot product of `weights` with `(vector - mean) / scale`, then add `offset` and apply the logistic transform. Feature order is the contiguous column order from `matrix()` in [confidence21.py](confidence21.py). The output is a research ranking trained on reviewed candidate windows. Onset and release each have their own coefficients and diagnostics. Do not copy model outputs into a general-purpose probability field.

## Orthographic examples

| Case | Acoustic-to-display treatment |
|---|---|
| Several letters for one sound | A `sh` grapheme group may share one /ʃ/ occurrence and onset/release. |
| Several sounds for one letter | In `box`, /k/ and /s/ can each carry a separate edge internally while both link to `x` as one display group. |
| Silent letters | In `knight`, retain authored `k` and `gh` with an explicit silent association. Display joins them to supported neighbours without creating timing evidence for either. |
| Reduced function words | Authored `and` can link to /ən/ or /n/ through a language-specific pronunciation route. Glyph clusters with omitted sounds can join the same unresolved block. |
| Sustained vowel | A held `a` with vibrato remains one support region and one display association. Preserve continuous pitch and intensity as expressive trajectories. |
| Repeated syllables | A stutter or repeated cut creates independent candidate IDs even for the same vowel. Multiple observed repeats may link to the same original display group until an editor chooses separate authored text. |
| Diphthongs | The shape transition of sung `No` can stay within a single ongoing vocalic group. A directional envelope change may support a viseme transition without producing an extra glyph tick. |
| Unresolved group | The trailing consonant in `Clocked` can remain a family hypothesis while adjacent glyphs share the observed interval. Leave the association nullable. |
| Invented-language text | Preserve the authored runes or glyphs and any user-supplied grapheme mapping. Stable local pattern IDs and recurring occurrences can be rendered as an unresolved block with no invented phonemes. |

A display mapping consumer needs a versioned grapheme-cluster list, a pronunciation-variant or manual mapping for each language, edit-safe stable word IDs, support for one-to-many and many-to-one links, and a fallback for unresolved regions. A bidirectional script or ligature may contain several graphemes in one shaped glyph. Keep shaping outside the acoustic stream.

## Visor and Acoustic Core

A future native core can transport source clocks, independent events, nullable pitch, level, envelope movement, endpoint and renewal evidence without text dependencies. Drawing sustained visemes, smooth activity/idle transitions and intensity-driven light can consume these independently. Humming, whistling, yodelling, laugh-like rhythms and digital retriggers can reuse the same descriptors at distinct temporal scales. Acoustic pattern similarity is an observable relationship. Renewed articulation, phonetic identity, word identity and electronic delay remain separate hypotheses. E21 adds no project-format dependency, glyph renderer or animation implementation.
