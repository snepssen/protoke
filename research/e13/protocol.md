# E13 preregistration

All E3 material and the E9–12 singer sets are retrospective. E12's five replay outputs, eight saved per-side predictions, registered stems, NUS labels and model weights are immutable. Reuse E12 cached out-of-fold predictions for development and its development-only predictions for evaluation. Never use those cross-fitted scores as training features for a second learner. No full-song inference.

## Diagnosis before fitting

Among 921 development pairs with two matched identities, 200 native releases exceeded 100 ms. Of those 95 were early and 105 late. Replacing the end with the next native onset rescued 110 but lost 59. At native gaps of −120 to −50 ms, 71/76 annotated pairs were within 30 ms of contact. At gaps above 400 ms only 4/20 were. The gap carries information but the end cannot always be copied. E12's 16/25 false initials after muting motivate an explicit null state anchored to the surviving suffix.

## Loss budget and selection

For each partition separately, at 100 ms lose at most floor(0.0025 × originally correct starts) and floor(0.005 × originally correct ends). Starts control the visible highlight and are already stronger. Limit damage to one per 400 good starts or 200 good ends, well below E12's release damage. Require zero new crossings at 200 or 500 ms, zero edits to manual, unreliable or untimed words and to priors with E12 trust100 ≥ .90. Require ≥5% fewer word fixes per partition, unchanged identity coverage, improved release P95 and independent confirmation for future consideration. No promotion here. All crossings use the original exact or normalised pairs. Re-score workload separately with E5. Report weaker and unrestricted controls even when unsafe.

Select from predeclared confidence cuts on leave-one-development-song-out predictions only. Among safe cuts minimise 100 ms word fixes, then lost edges, then number moved. Include abstain-all. Freeze code, cutoffs and input hashes before retrospective scoring on 06–08. Report fixed sweeps without choosing a new operating point. No label-driven iteration after evaluation. Score E12 adaptive, inferred, native, contact, joint and a reference-assisted candidate choice. Instrument damage even for controls. Repeats retain E12 run inventory. Masked, attenuated, deleted and mixed initial controls are synthetic interventions on existing recordings. Keep them separate from genuine human labels.

## Stage C comparison

The first dev-only run gave 385 fixes with gated full features and 374 with spacing, duration, timing type and weak IPA classes at the same cuts. Apply the same predeclared end-first grid independently to full, reduced (without character scores) and geometry plus context. Select with the same ordering across variants. Retain all sweeps and the full-feature ungated control. No E13 evaluation predictions have been generated.
