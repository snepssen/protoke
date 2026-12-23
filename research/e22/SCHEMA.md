# Protected alignment contract, revision 1

E22 is renderer-neutral. Its inputs preserve E20 partial-pronunciation data and E21 continuous acoustic measurements. The published word clock, original track samples and manual locks remain authoritative.

| Layer | Representation |
|---|---|
| Source clock | Stable recording/lane key, master rate, master sample offset and frame extent. A registered lane conveys provenance. Speaker identity can remain unknown. Evidence files with their own grids declare whether they already use master samples. |
| Acoustic observation | Immutable observation ID and integer sample support in the original event table. The E19 digest and clip identify the table. Include unused observations and alternative intervals. |
| Articulation | Evidence-linked hypothesis with observed support alternatives, optional onset and release, family alternatives, continuity, renewal and a continuous pitch/intensity/shape reference. Retain the membership of each constituent observation. |
| Pronunciation | Word-scoped expected inventory, acoustic identity hypotheses, direction/route alternatives, optional omitted and unaligned slots, distinct onset and release and syllable candidates. Weak family hypotheses leave phonetic identity null. |
| Competitive ownership | Candidate claims against the source/lane over up to two adjacent words around a word. Compatible independent overlap, shared coarticulation hypothesis and competing attribution each preserve the original event. |
| Orthographic association | Unicode grapheme ranges, UTF‑16 ranges for browser transfer, expected phoneme-token ranges, and possibly many-to-many alternatives. Silent graphemes can attach to visible neighbours without an acoustic coordinate. Ambiguous and unidentified language mappings can be null. |
| Presentation | Clocked grapheme ranges in order. String shaping occurs downstream. An internal display cut must cite an accepted landmark sample where the orthographic mapping permits a unique transition. Word cuts use source authority. Interpolation is separate and null in E22. |

## Registry and fusion

A registry entry is scoped to the recording/lane, word ID, inventory slot, role, master sample and observation IDs. The ID serializes this composite per registered clip. Use the complete clip namespace and source provenance when exchanging it. An alternative with a different sample or different observations has its own entry. The evidenceByStage field carries E20, E21 combined and E22 publication decisions for that exact identity. The unresolvedConflicts field retains values from the guarded temporal completion pass. The family score, endpoint localisation, direction, continuity and assignment have separate authority. Confidence in acoustic existence and confidence in visual association have different meanings.

- **Manual** is absolute. A user can edit in the authoritative project workflow.
- **Protected automatic** denotes an E20-qualified hypothesis. Retain it unless independently supported evidence justifies a compatible replacement.
- **Newly accepted** denotes an E22 interpretation supported by an unchanged-gate E21 endpoint or a corroborated, locally bounded endpoint.
- **Alternative** or **superseded automatic** entries persist as addressable hypotheses outside the chosen path.

In fusion.json, publishedWord is copied exactly, including lock flags. The group’s associatedSupport is the frozen E20 path support. The endpointEvidence field contains separately resolved support per role and may link to additional independent observations. It retains original source sample bounds, including any support outside the published word. Presentation keeps existing E20 cuts when the corresponding acoustic landmark survives. If a valid onset and release share one visual transition, both can remain available while only one can split the display. The current and baseline unassigned event ID lists describe their respective working paths.

In articulations.json, observedSupports lists individual original intervals. The contract stores gaps between these intervals explicitly through their coordinates. Frame files are linked by digest. E21’s sustained passage and E18/E12 raw grid remain available with the same original coordinates. Null pitch or phonetic identity has explicit meaning. Repeated sounds and electronic copies can share a similarity hypothesis and retain unique occurrence IDs.

## Orthographic projection

The orthographic file binds to the same words and clocks. The graphemes list represents Unicode extended grapheme clusters. Its utf16 coordinates index the untouched displayed string. The groups list links expected phone groups to candidate orthographic ranges. A cluster can map to several sounds, such as **x** for /ks/, and one sound can occupy a multi-grapheme range such as **sh**, **ch**, **ng** and **th**. Where a path cannot support an unambiguous transition, retain neighbouring characters as one display block. Glyphs may span several graphemes under font shaping. The browser prototype measures clipped ranges in the entire shaped word.

The four presentation arrays are whole word, syllable, supported sound and mixed. A consumer can choose whole-word fallback if the language, route or display shaping is unsupported. Adding authored mappings for other languages uses explicit pronunciation tokens plus grapheme links. Invented or unscripted sounds may remain unassigned while their acoustic trajectories still drive a visor or other visual instrument.

## Compatibility

Use a major version for a different clock, provenance or timing-authority model. Adding optional evidence fields or diagnostics is backward compatible when unknown fields can be ignored. Consumers must allow nullable roles, preserve original observation coordinates, and reject malformed non-monotone display paths. Persist display edits independently of source observations and the automatic registry. Include schema version and media provenance when crossing apps or tool boundaries. Voice Forge, Interpreter Forge, Stem Forge, Media Preflight and a future Acoustic Core CLI can consume the same clock, event and evidence types without a Protoke document or rendering dependency.
