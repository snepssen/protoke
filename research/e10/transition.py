"""Capture actual emitted poses in the shared ASS generator, including the grid."""

import os, sys, time, json
from pathlib import Path
from unittest.mock import patch
import face_render as fr, face_presets

D = Path(os.environ["E10_DIR"])
DIALS = face_presets.clean(
    dict(
        mouth=dict(width=0.96, aperture=0, curve=0.12, skew=-0.95, weight=1.2, jag=0),
        sharpness=0.18,
    )
)
words = [dict(text="a", start=0.4, end=1.0), dict(text="o", start=4.2, end=4.65)]


def capture(label):
    output = []
    clock = []
    draw = fr.face_shapes_for
    mouth = fr.face_visemes.mouth_at

    def track(keys, t, hint):
        clock.append(t)
        return mouth(keys, t, hint)

    def log(pose, *args):
        if clock:
            output.append([clock[-1], *pose.mouth.values(), pose.sharpness])
        return draw(pose, *args)

    opts = dict(
        dials=DIALS,
        placement="center",
        style="matrix",
        columns=54,
        scale=0.79,
        motion=0,
        step_rate=30,
        glow=False,
    )
    with patch.object(fr, "face_shapes_for", log), patch.object(fr.face_visemes, "mouth_at", track):
        doc, n, _ = fr.build_face_ass(words, 5.6, **opts)
    start = time.monotonic()
    for _ in range(10):
        assert fr.build_face_ass(words, 5.6, **opts)[0] == doc
    r = dict(poses=output, seconds=(time.monotonic() - start) / 10, events=n, dials=DIALS)
    (D / (label + ".ass")).write_text(doc)
    (D / (label + ".json")).write_text(json.dumps(r))
    print(
        n,
        r["seconds"],
        [
            (round(row[0], 3), round(row[2], 2), round(row[4], 2))
            for row in output
            if 0.7 <= row[0] <= 1.55
        ],
    )


if __name__ == "__main__":
    capture(sys.argv[1])
