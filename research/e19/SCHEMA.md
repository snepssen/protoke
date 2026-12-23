# Protoke research hierarchical timing format 1

The top-level object has `schema`, `clock` and `clips`. A clip records `masterRate`, `excerptOriginSample`, `sampleFrameCount` and `lane`. All fields named `startSample` or `endSample` in the hierarchy are integer **master** samples. A null endpoint is unresolved. The master rate defines sample duration. The published word interval comes from the immutable native proposal in A and B. The C candidate and accepted timing are separate payloads. Neither changes project state.

| Record | Timing and evidence |
|---|---|
| `events` | Independent hypothesis ID, span, source, broad-family score map, boundary confidences, anchor-specific pitch coverage and activity, voicing, coherence, restart cue, evidence frame slice, optional association IDs and linguistic identity. The family for an unassigned event can remain unknown. Competing spans coexist. |
| `regions` | Coherence-based spans independent of words. Regions and events can overlap. |
| `phrases` | Optional associations formed by clusters of existing timed words. No inferred phrase identity. |
| `words` | Native time, manual-lock state, original word text, optional pronunciation route, syllable and group hypotheses, source, alternate paths, links to any shared acoustic events and eligibility for rendering. |
| `syllables` | Contiguous group indices and optional audible bounds from supported groups. These are pronunciation hypotheses. |
| `soundGroups` | A family, a list of expected phones, onset and release preferences and the source occurrence IDs. Multiple continuous regions may realise one group. An unresolved group can point to shared evidence with no assigned interval. |
| `strictGroups` | Mode A retained for comparison. |
| `open` | A known start or known release. Unassigned gaps are unresolved. |
| `junctions.json` | An explicitly **excerpt-local** diagnostic stream. Contains independent release and attack, signed gap, alternate pairs, raw acoustic evidence, soft ownership hypotheses and the separate `masterOffset`. |
| `word-proposals.json` | Optional proposed and accepted word intervals as integer master samples. |

The reusable timing values are separate from visual display. The source group carries optional `spellingGroup` and `displayGlyphGroup` associations. They remain null in E19. A renderer cannot infer either one from the number of phones. A silent letter can have a display association and no timed group. A digraph can map multiple glyphs to one articulated sound. A diphthong may carry multiple phones or trajectories within one region. Several groups can point to common evidence without claiming separate or simultaneous performances. Optional reduced forms and alternatives retain their own paths.

## Resolution selection

A consumer requests word, syllable or sound-group resolution. If a word has complete direction-agreed groups, independent endpoint scores, monotone observed spans inside the published word and no contested claims, it is eligible for sound-group display. A well-supported syllable sequence is checked independently. When requested granularity lacks sufficient evidence, the consumer falls back locally to the finest allowed supported level. The word uses its original clock in all modes. Display interpolation can be an explicit fallback effect but has no recognised-boundary status.

Use the same event stream for lyric and visor consumers. Only linguistic associations drive lyric text. Any independent acoustic hypothesis can drive a low-commitment visual envelope according to acoustic confidence. An unlinked event is an observation to inspect, even if its reported class is sustained, leakage or unresolved.

| Acoustic behaviour | Evidence available to an expressive consumer |
|---|---|
| Humming | When voicing and low spectral movement persist, hold a voiced gesture. Humming identity remains optional. |
| Whistling | Use stable narrow-band and activity evidence when tracked. Existing quiet-whistle controls show this can be missed. Do not invent a mouth shape from missing F0. |
| Yodelling | Modulate pitch and voicing over stable articulation spans. Pitch jumps do not by themselves imply a fresh syllable. |
| Laughing | Permit voiced/noisy pulses and restarts to drive independent activity. E19 has no validated laughter classifier. |
| Stuttering | Retain separate corroborated attack and restart cues and carry repeated occurrence IDs even under one word. |
| Sustained vowels | Maintain continuity and animate pitch or energy modulation on the same interval. Treat tail and renewed articulation as competing explanations when support is ambiguous. |
