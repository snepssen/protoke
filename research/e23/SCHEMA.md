# E23 pilot evidence and presentation contract

The native signal cache and protected presentation cache are independent. Both are local and optional. Neither changes the existing project file schema, saved presets, original observations or published word positions.

## Native acoustic evidence

Native output is a versioned analysis envelope with exact source SHA-256, lane SHA-256, source role, master rate, master sample count, hop and model identity if installed. The native cache identity also includes the helper contract and exact weights file hash. Cache entries are written atomically after feature and model computation. Cold and cached results share the same analysis schema.

- **Events** carry independent onset or release roles, an original master-sample position, a stable role/source-local ID, and a score. These are unassigned candidates. Their IDs do not imply that onset and release belong to the same articulation. The E9 learned and signal-only routes use distinguishable IDs.
- **Trajectory** stores one descriptor about every 10 ms. Level is source-relative within the chosen analysis window. Pitch and strength describe periodicity, with missing pitch represented as null. Shape, frication, continuity and renewal remain separate. The optional E9 and E10 outputs depend on the presence and provenance of private model material.
- **Diagnostics** can hold short full-resolution reference vectors, including 94 source features, spectral power probes, 66 context columns, E9 and E10 outputs and the input to the YIN pitch tracker. They are capped at 15 seconds and the full-song runtime cache excludes them.

No linguistic association is added to the native stream. Visor consumers may follow continuous pitch, intensity, shape and voice/idle evidence without an ASR word. Renewal support, physical articulation and recognised identity remain different hypotheses. A continuous vowel may contain several movements. E23 does not change the Matrix rendering or classify a rhythmic sequence as a specific human expression.

## Protected compatibility projection

A presentation snapshot uses the E22 strict-additive contract. It is keyed to the exact audio digest, exact source rate and source length. Rows require identical text and master-clock endpoints, a unique word match, reliable timing and no active manual lock or deliberate untimed mark. A confirmed ordinary or manually approved sidecar takes precedence. The snapshot retains original edge times and origin. Each internal segment must start at observed evidence, and the slice list must preserve the text and cover the authoritative interval without gaps. Unsupported split points stay in one unresolved presentation span.

The same word/segment metadata feeds Sync and the existing composition and ASS preparation. The legacy display renderer rounds its own cue positions to centiseconds. This is presentation quantisation. Original acoustic samples are unchanged. Display cues are chosen locally for the selected mode. Cache misses use the stable presentation path. There is no interpolated acoustic timestamp.

The opt-in control applies to a queue and starts unset. Reopening runs ordinary preparation, then checks the exact cache again if enabled. A stale input, old schema or absent cache leaves the project readable and exportable. Mode selection in the pilot is queue-local. The project keeps its native editor and stable display settings.

## Compatibility

Use a major version for changed sample authority, geometry or weight schema. Compatible additions are optional fields. A native caller should treat event identity, alternate hypotheses, observed support and presentation as separate records. Future E16–E22 native integration must explicitly establish the checkpoints and ownership preconditions before upgrading these candidates to protected landmarks.
