# E20 benchmark appendix

## E19 gate failures

| Criterion | Any involvement | Only reason |
|---|---|---|
| missingGroup | 1418 | 403 |
| outsideWord | 928 | 20 |
| releaseConfidence | 350 | 1 |
| onsetConfidence | 297 | 0 |
| directionalDisagreement | 235 | 1 |
| noMultipleGroups | 154 | 39 |
| contested | 140 | 0 |
| invalidOrder | 57 | 0 |

## Observed internal boundaries

Both-edge counts require both acoustic endpoints of the group. The partial gate publishes individual internal edges only, so no complete group is implied by these counts.

| Outer anchors | Method | Predicted | Reference | Hits 20 | P20 | R20 | Hits 30 | P30 | R30 | Hits 50 | P50 | R50 | Both edges 30 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| reference | A | 31 | 48 | 22 | 0.710 | 0.458 | 26 | 0.839 | 0.542 | 27 | 0.871 | 0.562 | 24 |
| reference | Bforward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 22 |
| reference | Bbackward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 22 |
| reference | Bjoint | 36 | 48 | 26 | 0.722 | 0.542 | 31 | 0.861 | 0.646 | 31 | 0.861 | 0.646 | 26 |
| reference | Bagreement | 31 | 48 | 22 | 0.710 | 0.458 | 27 | 0.871 | 0.562 | 27 | 0.871 | 0.562 | 22 |
| reference | unanchored | 36 | 48 | 26 | 0.722 | 0.542 | 31 | 0.861 | 0.646 | 31 | 0.861 | 0.646 | 26 |
| reference | partial | 25 | 48 | 20 | 0.800 | 0.417 | 25 | 1.000 | 0.521 | 25 | 1.000 | 0.521 | 0 |
| early20 | A | 25 | 48 | 13 | 0.520 | 0.271 | 16 | 0.640 | 0.333 | 17 | 0.680 | 0.354 | 14 |
| early20 | Bforward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 22 |
| early20 | Bbackward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 22 |
| early20 | Bjoint | 36 | 48 | 26 | 0.722 | 0.542 | 31 | 0.861 | 0.646 | 31 | 0.861 | 0.646 | 26 |
| early20 | Bagreement | 31 | 48 | 22 | 0.710 | 0.458 | 27 | 0.871 | 0.562 | 27 | 0.871 | 0.562 | 22 |
| early20 | unanchored | 36 | 48 | 26 | 0.722 | 0.542 | 31 | 0.861 | 0.646 | 31 | 0.861 | 0.646 | 26 |
| early20 | partial | 25 | 48 | 20 | 0.800 | 0.417 | 25 | 1.000 | 0.521 | 25 | 1.000 | 0.521 | 0 |
| late20 | A | 22 | 48 | 17 | 0.773 | 0.354 | 21 | 0.955 | 0.438 | 22 | 1.000 | 0.458 | 18 |
| late20 | Bforward | 33 | 48 | 22 | 0.667 | 0.458 | 27 | 0.818 | 0.562 | 27 | 0.818 | 0.562 | 22 |
| late20 | Bbackward | 33 | 48 | 22 | 0.667 | 0.458 | 27 | 0.818 | 0.562 | 27 | 0.818 | 0.562 | 22 |
| late20 | Bjoint | 35 | 48 | 26 | 0.743 | 0.542 | 31 | 0.886 | 0.646 | 31 | 0.886 | 0.646 | 26 |
| late20 | Bagreement | 30 | 48 | 22 | 0.733 | 0.458 | 27 | 0.900 | 0.562 | 27 | 0.900 | 0.562 | 22 |
| late20 | unanchored | 35 | 48 | 26 | 0.743 | 0.542 | 31 | 0.886 | 0.646 | 31 | 0.886 | 0.646 | 26 |
| late20 | partial | 24 | 48 | 20 | 0.833 | 0.417 | 24 | 1.000 | 0.500 | 24 | 1.000 | 0.500 | 0 |
| early60 | A | 19 | 48 | 6 | 0.316 | 0.125 | 8 | 0.421 | 0.167 | 9 | 0.474 | 0.188 | 7 |
| early60 | Bforward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 24 |
| early60 | Bbackward | 34 | 48 | 22 | 0.647 | 0.458 | 27 | 0.794 | 0.562 | 27 | 0.794 | 0.562 | 24 |
| early60 | Bjoint | 35 | 48 | 24 | 0.686 | 0.500 | 29 | 0.829 | 0.604 | 29 | 0.829 | 0.604 | 26 |
| early60 | Bagreement | 33 | 48 | 22 | 0.667 | 0.458 | 27 | 0.818 | 0.562 | 27 | 0.818 | 0.562 | 24 |
| early60 | unanchored | 35 | 48 | 24 | 0.686 | 0.500 | 29 | 0.829 | 0.604 | 29 | 0.829 | 0.604 | 26 |
| early60 | partial | 27 | 48 | 18 | 0.667 | 0.375 | 23 | 0.852 | 0.479 | 23 | 0.852 | 0.479 | 0 |
| late60 | A | 19 | 48 | 14 | 0.737 | 0.292 | 17 | 0.895 | 0.354 | 17 | 0.895 | 0.354 | 12 |
| late60 | Bforward | 31 | 48 | 18 | 0.581 | 0.375 | 23 | 0.742 | 0.479 | 23 | 0.742 | 0.479 | 18 |
| late60 | Bbackward | 31 | 48 | 18 | 0.581 | 0.375 | 23 | 0.742 | 0.479 | 23 | 0.742 | 0.479 | 18 |
| late60 | Bjoint | 34 | 48 | 23 | 0.676 | 0.479 | 28 | 0.824 | 0.583 | 28 | 0.824 | 0.583 | 23 |
| late60 | Bagreement | 27 | 48 | 18 | 0.667 | 0.375 | 23 | 0.852 | 0.479 | 23 | 0.852 | 0.479 | 18 |
| late60 | unanchored | 34 | 48 | 23 | 0.676 | 0.479 | 28 | 0.824 | 0.583 | 28 | 0.824 | 0.583 | 23 |
| late60 | partial | 14 | 48 | 11 | 0.786 | 0.229 | 13 | 0.929 | 0.271 | 13 | 0.929 | 0.271 | 0 |
| early100 | A | 20 | 48 | 6 | 0.300 | 0.125 | 8 | 0.400 | 0.167 | 9 | 0.450 | 0.188 | 7 |
| early100 | Bforward | 27 | 48 | 15 | 0.556 | 0.312 | 20 | 0.741 | 0.417 | 20 | 0.741 | 0.417 | 17 |
| early100 | Bbackward | 24 | 48 | 5 | 0.208 | 0.104 | 9 | 0.375 | 0.188 | 9 | 0.375 | 0.188 | 7 |
| early100 | Bjoint | 27 | 48 | 12 | 0.444 | 0.250 | 17 | 0.630 | 0.354 | 17 | 0.630 | 0.354 | 15 |
| early100 | Bagreement | 16 | 48 | 5 | 0.312 | 0.104 | 9 | 0.562 | 0.188 | 9 | 0.562 | 0.188 | 7 |
| early100 | unanchored | 27 | 48 | 12 | 0.444 | 0.250 | 17 | 0.630 | 0.354 | 17 | 0.630 | 0.354 | 15 |
| early100 | partial | 13 | 48 | 5 | 0.385 | 0.104 | 9 | 0.692 | 0.188 | 9 | 0.692 | 0.188 | 0 |
| late100 | A | 12 | 48 | 7 | 0.583 | 0.146 | 8 | 0.667 | 0.167 | 8 | 0.667 | 0.167 | 5 |
| late100 | Bforward | 27 | 48 | 15 | 0.556 | 0.312 | 19 | 0.704 | 0.396 | 19 | 0.704 | 0.396 | 14 |
| late100 | Bbackward | 26 | 48 | 17 | 0.654 | 0.354 | 21 | 0.808 | 0.438 | 21 | 0.808 | 0.438 | 16 |
| late100 | Bjoint | 27 | 48 | 16 | 0.593 | 0.333 | 20 | 0.741 | 0.417 | 20 | 0.741 | 0.417 | 15 |
| late100 | Bagreement | 22 | 48 | 15 | 0.682 | 0.312 | 19 | 0.864 | 0.396 | 19 | 0.864 | 0.396 | 14 |
| late100 | unanchored | 27 | 48 | 16 | 0.593 | 0.333 | 20 | 0.741 | 0.417 | 20 | 0.741 | 0.417 | 15 |
| late100 | partial | 8 | 48 | 4 | 0.500 | 0.083 | 6 | 0.750 | 0.125 | 6 | 0.750 | 0.125 | 0 |
| predicted | A | 10 | 44 | 6 | 0.600 | 0.136 | 9 | 0.900 | 0.205 | 9 | 0.900 | 0.205 | 5 |
| predicted | Bforward | 22 | 44 | 14 | 0.636 | 0.318 | 17 | 0.773 | 0.386 | 17 | 0.773 | 0.386 | 12 |
| predicted | Bbackward | 22 | 44 | 13 | 0.591 | 0.295 | 16 | 0.727 | 0.364 | 16 | 0.727 | 0.364 | 10 |
| predicted | Bjoint | 24 | 44 | 15 | 0.625 | 0.341 | 18 | 0.750 | 0.409 | 18 | 0.750 | 0.409 | 12 |
| predicted | Bagreement | 19 | 44 | 12 | 0.632 | 0.273 | 15 | 0.789 | 0.341 | 15 | 0.789 | 0.341 | 10 |
| predicted | unanchored | 24 | 44 | 15 | 0.625 | 0.341 | 18 | 0.750 | 0.409 | 18 | 0.750 | 0.409 | 12 |
| predicted | partial | 13 | 44 | 10 | 0.769 | 0.227 | 13 | 1.000 | 0.295 | 13 | 1.000 | 0.295 | 0 |

## Predicted-boundary timing by side

| Method | Side | Proposed | Reference | Correct 30 | Median ms | P95 ms |
|---|---|---|---|---|---|---|
| A | onset | 8 | 22 | 7 | 10.703 | 88.931 |
| A | release | 2 | 22 | 2 | 11.735 | 19.296 |
| Bforward | onset | 14 | 22 | 10 | 18.095 | 116.961 |
| Bforward | release | 8 | 22 | 7 | 10.884 | 538.014 |
| Bbackward | onset | 17 | 22 | 11 | 19.705 | 116.077 |
| Bbackward | release | 5 | 22 | 5 | 12.676 | 19.705 |
| Bjoint | onset | 17 | 22 | 11 | 19.705 | 124.961 |
| Bjoint | release | 7 | 22 | 7 | 9.093 | 19.490 |
| Bagreement | onset | 14 | 22 | 10 | 18.095 | 116.961 |
| Bagreement | release | 5 | 22 | 5 | 12.676 | 19.705 |
| unanchored | onset | 17 | 22 | 11 | 19.705 | 124.961 |
| unanchored | release | 7 | 22 | 7 | 9.093 | 19.490 |
| partial | onset | 9 | 22 | 9 | 15.488 | 21.896 |
| partial | release | 4 | 22 | 4 | 15.329 | 19.813 |

## Cached predicted words by take

| Take | A correct | B joint correct | Partial correct | Eligible edges |
|---|---|---|---|---|
| MCUR/sing/10 | 1 | 4 | 4 | 10 |
| SAMF/sing/09 | 2 | 5 | 0 | 18 |
| VKOW/sing/19 | 0 | 1 | 1 | 2 |
| ZHIY/sing/14 | 6 | 8 | 8 | 14 |

## Competitive ownership after decoding

| Word horizon | Conflicting pairs | Independent overlap hypotheses | Observed groups | Accepted edges | Words with accepted edges |
|---|---|---|---|---|---|
| 1 | 116 | 51 | 1990 | 1281 | 763 |
| 3 | 0 | 41 | 1879 | 1359 | 799 |
| 5 | 0 | 41 | 1879 | 1359 | 799 |

## Confusable same-family priors

| Word horizon | Reference groups | Predicted | Both edges correct | Wrong neighbour | Competing pairs |
|---|---|---|---|---|---|
| 1 | 36 | 36 | 10 | 18 | 18 |
| 3 | 36 | 20 | 10 | 2 | 2 |

## Coverage on the karaoke excerpts

| Song | Words | Complete groups | Complete syllables | Partial groups | Partial syllables | Accepted internal edges | Whole-word fallback |
|---|---|---|---|---|---|---|---|
| 01 | 142 | 0 | 0 | 85 | 13 | 162 | 57 |
| 02 | 163 | 0 | 0 | 78 | 9 | 113 | 85 |
| 03 | 174 | 0 | 0 | 85 | 13 | 134 | 89 |
| 04 | 310 | 1 | 0 | 166 | 11 | 289 | 143 |
| 05 | 191 | 0 | 0 | 88 | 7 | 151 | 103 |
| 06 | 182 | 0 | 0 | 88 | 9 | 151 | 94 |
| 07 | 264 | 1 | 0 | 97 | 10 | 164 | 166 |
| 08 | 190 | 1 | 0 | 109 | 6 | 195 | 80 |
| All | 1616 | 3 | 0 | 796 | 78 | 1359 | 817 |
