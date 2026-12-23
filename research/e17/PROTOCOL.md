# E17 experiment plan

Re-score frozen E16 paths with the inherited one-to-one matcher. Complete events exclude uncertain annotations and clip cuts. Training examples in unknown areas carry no loss. The corpus is retrospective.

Learn separate onset and release preferences from context around existing proposals. Shift each side within 45 ms. Compare shared state cuts with independently shifted versions, then add short restart branches inside coherent regions using interruption and attack evidence. Retain the native state path and immutable E15 candidates. Use no lyric, track, clip identifier or absolute time feature.

For each outer song, use its frozen E13–E16 evidence for evaluation. For each of the six training songs regenerate E13 learned peaks, E15 additive repairs and E16 coherence using the other five songs. Use the same fixed state settings for these training examples, with cut spacing and height taken from the centre of the E16 parameter grid (68 ms, 0.32). This avoids passing an outer song's labels indirectly through frozen upstream predictions for training songs. Use separate logistic fits with fixed regularisation for endpoint and interval scores. Fit the score scale on training examples only. Predeclare thresholds and sweep risk versus coverage without selecting them on outer results.

Compare protected additions with a one-for-one, local reassignment that charges the score of the displaced candidate plus a fixed margin. Compare strict and permissive margins at both inherited per-clip budgets. Conflicting alternatives may remain unresolved. Test artificial repeats and controls separately from the recording-held-out clips. Preserve the existing sound families and lexical evidence downstream.
