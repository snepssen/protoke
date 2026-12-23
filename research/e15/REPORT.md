# E15 • Weak-release recovery at the E13 proposal budget

At exactly **323 complete proposals**, E15's open-start repair recovered **153 of 459 reference intervals**, up from **149 for E13** and **147 for E14**. The stricter donor rule achieved the same 153 with only one lost E13 match. It retained the original release of T02's “be” and the neighbouring “s” and “has” intervals. The gain is modest and retrospective.

## Equal proposal comparison

Each of the 63 clips receives its original E13 quota. A match requires both edges within 30 ms, with one-to-one assignment, and scores against the same 459 eligible E13 reference intervals. E14's own ranking uses its selected pairing scores to choose its proposals within each quota. The common-score comparison instead ranks the same E14 proposals with the recording-held-out E15 classifier. The scorer sees cached acoustic features only. Its training candidate streams come from E9 and E11 on six recordings and never include the held-out recording's labels or predictions trained on them. All three explicitly uncertain spans and the established clip-cut margins remain outside the primary mask.

| Configuration | Complete proposals | Correct | Precision | Recall | Gained vs E13 | Lost vs E13 |
|---|---:|---:|---:|---:|---:|---:|
| E13 greedy | 323 | 149 | 46.1% | 32.5% | 0 | 0 |
| E14 with native score | 323 | 147 | 45.5% | 32.0% | 6 | 8 |
| E14 with shared E15 score | 323 | 144 | 44.6% | 31.4% | 11 | 16 |
| E15 open-start repair | 323 | **153** | **47.4%** | **33.3%** | 9 | 5 |
| E15 open repair with stricter donor rule | 323 | **153** | **47.4%** | **33.3%** | 5 | 1 |
| E15 allowing guarded moves of existing releases | 323 | 150 | 46.4% | 32.7% | 11 | 10 |
| E15 confidence ranking without retention | 323 | 138 | 42.7% | 30.1% | 25 | 36 |

The open-repair branch used 17 swaps. It retained all 13 previously matched intervals adjacent to a repaired onset, with both samples unchanged. All five losses were removed elsewhere in their clips to accommodate the fixed count. The stricter rule admits a donor only when an internal attack is corroborated by the fixed detectors. It used eight swaps and retained all six previously matched immediate neighbours at the same samples. One distant donor, T13's “my (y extended),” was a correct E13 match. This example shows how an internal attack can occur within a labelled extension. The stricter donor rule was specified after inspecting the primary losses and remains a secondary result.

The strict variant gained matches in four recordings, tied in two and lost one in Little Oddball. The reference-assisted ceiling was 213 complete matches at the fixed per-clip budgets within the guarded finite pool. That ceiling uses annotations for candidate selection. Unrestricted acoustic confidence ranked candidates poorly, and the difference between 153 and 213 suggests that ranking is still a larger bottleneck than simply adding peaks.

| Correct complete intervals by tolerance | 10 ms | 20 ms | 30 ms | 50 ms | 100 ms |
|---|---:|---:|---:|---:|---:|
| E13 | 75 | 123 | 149 | 171 | 228 |
| E14 native rank | 72 | 118 | 147 | 174 | 233 |
| E15 open-start repair | 74 | 123 | 153 | 174 | 232 |
| E15 stricter donor rule | 76 | 124 | 153 | 174 | 232 |

Absolute release error median / P90 / P95 among matches at 30 ms was 7.3 / 22.4 / 24.7 ms for E13, 7.4 / 22.7 / 25.6 ms for equal-count E14, and 7.4 / 22.4 / 25.1 ms for the stricter E15 branch. Thus the main improvement is the number of matches, with similar timing errors among matches. Near-silence and uncovered regions remain unknown. Scoring all 563 intervals at 30 ms gives 150 matches for E13 and 154 for the strict E15 branch. The heuristic merge count fell from 52 to 47 with the strict rule, while splits held at 15.

E14's original unconstrained-budget result remains 156/459 from 363 proposals. For a separate higher-budget trade-off, appending E15 repairs to all E13 intervals gave **161/459 from 349 proposals** and preserved all 149 E13 matches. Those figures have different budgets and are supplementary to the table.

## T02 regression and diagnostic examples

| Mark | Listener span, ms | E13 span, ms | E14 selected span, ms | E15 open-only span, ms |
|---|---:|---:|---:|---:|
| s | 1104.8–1184.0 | 1107.5–1175.0 | 1107.5–1175.0 | 1107.5–1175.0 |
| has | 1182.1–1290.7 | 1175.0–1292.5 | 1175.0–1292.5 | 1175.0–1292.5 |
| be | 1308.9–1383.2 | 1307.5–1382.5 | 1307.5–1450.0 | **1307.5–1382.5** |

E14 extended “be” beyond the following detected attack at 1440.0 ms. E15 kept the E13 release at sample 66360, within 0.7 ms of the listener's release. The general guard rejects the E14-style extension because it changes established separation into overlap. The optional move-enabled branch selected an earlier release at 1375.0 ms and still matched “be”. The selected open-only branches preserved it exactly. T02 and its labels are used only by the post-inference regression check.

The strict repair detected T03's “uh” at 1292.5–1417.5 ms against 1298.5–1417.1 ms. The unconstrained donor variant recovered one more marked “da” on T43 but dropped a different matched “da” to pay for it. The stricter variant made no swap in T43. In T24, both open-only branches retain the correct E13 release of “I/ai”. Allowing guarded in-place moves loses that match. Directly replacing weakly scored complete spans remains risky even with the separation guard.

## Reproduction and limits

Run `./run.sh /absolute/path/to/new-private-run` from research/e15. It verifies both baseline manifests, reads the frozen observations and original reference, and writes the benchmark, per-clip comparison, repair decisions and sample-based acoustic layers. `verify15.py` compares the outputs across runs and checks the 63 clip quotas, release uniqueness, preservation of adjacent samples, master-clock mapping and T02. Models use existing caches. The first core pass took about 10 s and reached 237 MB peak RSS on the research Mac. This stage does not invoke music ASR.

The 563 annotations are medium-to-high-confidence references from a single listener who could see the waterfall. That can favour spectral boundaries. The cohort has already informed previous experiments and these are retrospective recording-held-out measurements. The original annotation clocks and baseline artifacts remain intact. The outputs are local research candidates. The strict-donor branch is the best match for a fixed quota and low disruption. Its one lost match is a case for distinguishing internal articulation from the boundary of an extended interval.
