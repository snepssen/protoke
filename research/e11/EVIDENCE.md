# protoke.evidence/1

This is a backend-independent JSON projection. The existing native protoke.acoustic-performance/2 cache remains authoritative for observations. Editor corrections and display settings retain their existing files. The app holds one projection in memory per prepared track and returns a compact summary in the studio track response. The private reviewer materialises the complete document as timeline.json. There is no new file to import.

| Field | Contract |
|---|---|
| schema, rate | Literal protoke.evidence/1 and positive integer master samples per second. Intervals are half-open. |
| sources | ID and role, plus SHA-256 and offsetUs when musical evidence supplies them. A fallback source ID only describes its role. It conveys no cross-file identity. |
| authored, recognised, performed, display | Independent reference text, unmodified recogniser output, performance occurrences and selected display rows. The authoring text can be empty. Multiple occurrence IDs can share sourceWordIDs through references. A missing span means unresolved. |
| performed[] | id, references, performed text, kind, manual flag, span, independent onset and offset provenance. Optional syllables, phones and groups have sample spans, labels and originating collection. Untrusted groups never override the display clock. |
| observations | Original V2 document with music fusion, event IDs, sample edges, activity, pitch and voicing, unvoiced intervals, classifications, repetition links, unexplained material, passages, provenance and costs. Its linkedWords indexes refer to V2 words, never to the display array. Associate edited occurrences by time and provenance. |
| frames | Equal-length arrays sample, activity, attack, release, continuity, articulation and illumination. A frame sample is round((origin + i × hop) × rate), using channel seconds. Never add a rounded integer hop repeatedly. The time query selects the preceding frame. |
| uncertainty | Event boundary uncertainty in seconds. Attack and release currently inherit event support, with internal onset markers also available. These are heuristic indications, without independent endpoint calibration. |

V2 channels include f0, voicing, centroid, flux, flatness, low/high band level, master level and music non-blank scores. Voicing is a pitch reliability proxy. The inexpensive continuity score uses voiced energy and spectral centroid change. Low resonance, narrow tone and frication cues describe shapes and are not phonetic class predictions. On unlinked full-mix events, evidence below 0.8 is suppressed. An isolated stem can still contain instruments.

The private sidecars extend the same clock. A clip.json lists masterRate, originSample and separate lane rates and origins. An event sample s in a clip V2 document maps to originSample + round(s × masterRate / observationRate). Stereo and vocal source offsets remain independent. The overlap example uses two V2 documents with the same master origin. It displays the backing lane separately. There is no automatic source attribution for simultaneous singers in one stem.

Research links.json records the five-second block origin in the clip ID, its rate, the word prior and candidate group spans in block samples. An inferred flag marks a constrained interpolation followed by a spectral peak. Absent spans stay unknown. A peak is evidence of a change, not proof of group identity. Song proposals.json uses original master seconds. The inspector does not send any of these proposals to the application. The E10 spectral evidence and its detailed uncertainty annotations remain available separately.

Only complete, in-order, editor-verified groups that reconstruct a word are eligible for group display. The existing adaptive syllable, word and dense-line choices remain. Progressive filling within a supported unit is visual interpolation. The new group contract has no production authoring UI or automatic producer. Literal stop closures, tracked formants, vibrato labels, independent phonetic confidence and a calibrated retrigger classifier are still research needs. The current representation can retain contours and observations without asserting such labels.
