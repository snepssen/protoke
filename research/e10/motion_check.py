"""Measure nonzero movement discontinuities at successive event seams."""

import re, sys
import numpy as np
from transition import D, DIALS, words, fr

doc, _, _ = fr.build_face_ass(
    words,
    5.6,
    dials=DIALS,
    placement="center",
    style="matrix",
    columns=54,
    scale=0.79,
    motion=1,
    step_rate=30,
    glow=False,
    tempo=103,
)
xy = np.array([list(map(float, row.split(","))) for row in re.findall(r"\\move\(([^)]+)\)", doc)])
errors = np.linalg.norm(xy[:-1, 2:] - xy[1:, :2], axis=1)
print(sys.argv[1], len(xy), float(errors.max()), int((errors > 0.1).sum()))
(D / (sys.argv[1] + "-moving.ass")).write_text(doc)
