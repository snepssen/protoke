"""Research only. Use the same parametric face, fixed matrix and native ASS layer."""

import json
import numpy as np
import face_shapes, face_render as fr, face_matrix, face_expression
from articulation import PROFILE, CASES, SR, D, states, LOOK
from native import W, H, FPS, render


def draw(name, animate=None, options=None, output=None):
    k, a, b = CASES[name]
    n = int(np.ceil((b - a) * FPS - 1e-6))
    data = dict(np.load(D / (name + ".npz")))
    classes, geometry, _ = states(name, data)
    times = np.arange(n) / FPS
    indices = np.searchsorted(data["t"], times * SR).clip(max=len(classes) - 1)
    cfg = dict(mouth=1.0, light=1.0, motion=1.0, ceiling=0.91, reduced=False)
    cfg.update(options or {})
    controls = (
        animate(name, data, classes, indices, times, cfg) if animate else [(0.78, 0, 0, 0, 0)] * n
    )
    eyes = face_expression.EyePerformance(b - a)
    bounds = fr.matrix_bounds(PROFILE)
    doc = [fr.ASS_HEADER.format(width=W, height=H, colour=fr.ass_colour("#51e3f2"))]
    rows = []
    for i, (t, j, (light, dx, dy, angle, groove)) in enumerate(zip(times, indices, controls)):
        target = PROFILE.mouth.blended(face_shapes.Mouth(*geometry[j]), np.clip(cfg["mouth"], 0, 1))
        pose = face_shapes.Face(
            PROFILE.eye.with_openness(PROFILE.eye.openness * eyes.openness_at(t)),
            target,
            PROFILE.sharpness,
        )
        extra = (fr.MOUTH_PARALLAX - 1) * fr.UNIT
        shapes = fr.face_shapes_for(pose, (dx * extra, dy * extra * 0.5))
        x, y = W * (0.5 + 0.81 * dx), H * 0.475 + W * 0.81 * dy

        def emit(dots, amount, glow):
            if not dots:
                return
            colour = fr.ass_colour(
                "#%02x%02x%02x" % tuple(round(v * amount) for v in (84, 237, 254))
            )
            tags = (
                f"\\an7\\pos({x:.2f},{y:.2f})\\frz{angle:.2f}\\shad0\\1c{colour}\\bord0\\blur0.45"
            )
            start, end = fr._ass_time(t), fr._ass_time((i + 1) / FPS)

            def layer(no, style):
                doc.append(
                    f"Dialogue: {no},{start},{end},Face,,0,0,0,{{{style}\\p1}}"
                    + fr._draw(dots, W * 0.81 / fr.UNIT)
                    + "\n"
                )

            if glow:
                layer(0, tags + f"\\1a&H{round(249 - 45 * amount):02X}&\\blur5")
            layer(1, tags)

        def panel(polys):
            return face_matrix.matrix_shapes(polys, columns=54, bounds=bounds)

        emit(panel(shapes[:2]), 0.76, False)
        mouth = panel(shapes[2:])
        if classes[j] == "hum" and not cfg["reduced"] and cfg["light"] > 0:
            focus = (t * 1.35 % 1 - 0.5) * 410
            wave = [cell for cell in mouth if abs(cell[0][0] - focus) < 38]
            emit([cell for cell in mouth if cell not in wave], light, True)
            emit(wave, min(cfg["ceiling"], light + 0.065), False)
        else:
            emit(mouth, light, True)
        rows.append(
            dict(
                sample=round((a + t) * SR),
                state=classes[j],
                mouth=LOOK[classes[j]],
                aperture=target.aperture,
                skew=target.skew,
                light=light,
                head=groove,
                x=dx,
                y=dy,
                tilt=angle,
            )
        )
    out = output or name
    (D / (out + ".ass")).write_text("".join(doc))
    (D / (out + ".frames.json")).write_text(json.dumps(dict(settings=cfg, frames=rows)))
    render(out, n, D / (name + ".wav"), check=name in ("lab", "firework", "yodel"))


if __name__ == "__main__":
    draw("lab", output="geometry")
