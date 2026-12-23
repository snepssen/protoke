"""Generate data plots from the predictions, references and source-rate measurements."""

import json
from PIL import Image, ImageDraw, ImageFont
import numpy as np
from features import OUT, measure, db, spectrum
from model import Predictor
from samples import corpus, read
from alignment import align
from scoring import quality
import os


def font(size):
    return ImageFont.truetype(
        os.environ.get("E9_FONT", "/System/Library/Fonts/Helvetica.ttc"), size
    )


def main():
    dark = "#101825"
    fg = "#edf4fc"
    dim = "#b0c1d3"
    green = "#66e3c8"
    gold = "#ffc572"
    pink = "#ff8da5"
    image = Image.new("RGB", (1540, 1080), dark)
    draw = ImageDraw.Draw(image)

    def label(x, y, s, size=21, color=fg):
        draw.text((x, y), s, font=font(size), fill=color)

    q = Predictor(OUT / "direct.pt")
    for take in ["probe", "reduced"]:
        obj = json.loads((OUT / "takes" / f"{take}.json").read_text())
        x, sr = read(OUT / "takes" / f"{take}.wav")
        t, v, _ = measure(x, sr)
        p = q(v)
        words = [
            align(dict(text=w["text"], start=w["start"] / sr, end=w["end"] / sr), t, v, p, sr, q.h)
            for w in obj["words"]
        ]
        (OUT / f"{take}-examples.json").write_text(
            json.dumps(
                dict(rate=sr, prior="Voice Forge schedules", words=words),
                default=lambda v: v.item(),
                indent=1,
            )
        )
    records = json.loads((OUT / "audit.json").read_text())["oracleGroups"]
    cases = [r for r in records if r["inventory"] == "p|u|l|i|ng"]
    label(52, 30, "The same sound sequence, two different outcomes", 38)
    label(
        52,
        86,
        "NUS-48E   /   MPUR 02   ·   oracle outer edges   ·   turquoise attack score   ·   amber release score",
        23,
        dim,
    )
    for i, r in enumerate(sorted(cases, key=lambda r: -r["correct"])):
        c = next(c for c in corpus("test") if c.name == r["clip"])
        start = int(c.name.split(":")[1])
        a, b = r["proposal"]["prior"]
        lo = a - round(0.07 * c.sr)
        hi = b + round(0.07 * c.sr)
        xx = lambda s: round(62 + (s - lo) * 1410 / (hi - lo))
        y = 160 + 432 * i
        label(
            58,
            y,
            f"{start + a / c.sr:.3f} s     ·     {r['correct']} of 5 groups within 30 ms at both edges",
            26,
            green if not i else pink,
        )
        centres = np.linspace(lo, hi, 1410).astype(int)
        f, power = spectrum(c.x, c.sr, 22, centres)
        band = np.searchsorted(f, np.geomspace(12000, 60, 155))
        z = np.clip((db(power[:, band].T) + 93) / 65, 0, 1)
        panel = np.stack([20 + 220 * z**2, 28 + 197 * z, 49 + 170 * z], axis=2).astype("uint8")
        image.paste(Image.fromarray(panel), (62, y + 82))
        t, x, _ = measure(c.x, c.sr)
        prob = q(x)
        for k, col in enumerate((green, gold)):
            draw.line(
                [(xx(s), y + 318 - 75 * v) for s, v in zip(t, prob[:, k]) if lo < s < hi],
                fill=col,
                width=3,
            )
        for (u, v, ph), g in zip([e for e in c.events if a <= e[0] < b], r["inventory"].split("|")):
            draw.line((xx(u), y + 79, xx(u), y + 318), fill=fg, width=1)
            label(xx(u) + 4, y + 50, f"{g}  /{ph}/", 17)
        draw.line((xx(b), y + 79, xx(b), y + 318), fill=fg, width=1)
        label(62, y + 334, "DP", 18, dim)
        spans = r["proposal"]["observations"]
        for link in r["proposal"]["hypotheses"][0]["links"]:
            ids = link["indices"]
            if ids:
                l, h = xx(spans[ids[0]]["span"][0]), xx(spans[ids[-1]]["span"][1])
                draw.rectangle((l, y + 332, h - 2, y + 363), fill="#2b4358")
                label(l + 5, y + 335, link["letters"] or "?", 18)
    label(
        58,
        1006,
        "White lines are reference edges. The lower bars show the spelling path over detected regions.",
        21,
        dim,
    )
    label(
        58,
        1037,
        "The spelling is supplied. Group labels remain hypotheses, including when a single region spans several letters.",
        20,
        dim,
    )
    image.save(OUT / "groups.png")
    image = Image.new("RGB", (1540, 920), dark)
    draw = ImageDraw.Draw(image)
    label(52, 32, "Spectral expansion and boundary recovery", 38)
    label(
        52,
        90,
        "Same original-speed detector   /   2× views mapped back to source samples   /   mean onset and offset F1",
        23,
        dim,
    )
    data = json.loads((OUT / "views.json").read_text())
    for i, (group, ms, title) in enumerate(
        [("sing", "30", "Sung phones  ·  30 ms"), ("digital", "10", "Constructed edges  ·  10 ms")]
    ):
        x = 335 + 600 * i
        label(x, 165, title, 27)
        for j, (key, name) in enumerate(
            zip(
                [
                    "original",
                    "resample",
                    "rubberband",
                    "wsola",
                    "phase",
                    "paul",
                    "short",
                    "features",
                ],
                [
                    "Original",
                    "Resampling",
                    "Rubber Band R2",
                    "WSOLA",
                    "Phase vocoder",
                    "Paulstretch 250 ms",
                    "Random phase 24 ms",
                    "Feature interpolation",
                ],
            )
        ):
            v = quality(data[key + ("-1" if j == 0 else "-2") + "-dry-before"]["direct"][group][ms])
            y = 237 + 72 * j
            if not i:
                label(52, y, name, 22)
            draw.rectangle((x, y, x + 466, y + 26), fill="#233446")
            draw.rectangle(
                (x, y, x + round(466 * v), y + 26),
                fill=green if not j else gold if j in [5, 6] else "#739cc5",
            )
            label(x + 480, y - 2, f"{v:.3f}", 22)
    label(
        52,
        842,
        "Paired subset only   ·   20 seconds of singing and 21 digital sequences. A longer rendering adds no source evidence.",
        21,
        dim,
    )
    image.save(OUT / "expansion.png")


if __name__ == "__main__":
    main()
