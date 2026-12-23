"""Private, portable microscope. Audio stays on the registered source clock."""

import json, base64
from pathlib import Path
import numpy as np
import soundfile as sf
from evidence import T, DEV, EVAL, track, load, read
from features import spectrum


def view(y, sr):
    centres = np.rint(np.arange(700) * sr * 0.002).astype(int)
    out = []
    for ms, cap in [(5.5, 12000), (44, 3000)]:
        freq, p = spectrum(y, sr, ms, centres)
        band = np.searchsorted(freq, np.linspace(cap, 0, 144)).clip(0, len(freq) - 1)
        db = 10 * np.log10(1e-12 + p[:, band].T)
        img = ((db + 95) * 3.25).clip(0, 255).astype("uint8")
        out.append(base64.b64encode(img.tobytes()).decode())
    return out


def main():
    cases = []
    for k in DEV + EVAL:
        a = track(k)
        rows = [r for r in load(k + "-decisions") if r["reference"] is not None and r["usable"]]

        def err(r, key):
            return abs(r[key] - r["reference"])

        def gain(r):
            return err(r, "prior") - err(r, "estimate")

        def choose(label, subset, rank):
            if not subset:
                return
            row = max(subset, key=rank)
            if any(
                row["song"] == v["song"] and row["index"] == v["index"] and row["side"] == v["side"]
                for v in cases
            ):
                return
            d = dict(
                **row,
                name=a["name"],
                label=label,
                views={},
                id=len(cases),
                start=round(row["prior"] * row["rate"]) / row["rate"] - 0.7,
            )
            for lane in ["lead", "backing", "master"]:
                path = a["sources"][lane]["path"]
                sr = sf.info(path).samplerate
                y, _ = read(path, round(d["start"] * sr), round(1.4 * sr))
                assert len(y) == round(1.4 * sr)
                sf.write(T / f"listen-{d['id']}-{lane}.wav", y, sr, subtype="PCM_24")
                d["views"][lane] = view(y, sr)
            cases.append(d)

        choose(
            "Recovered",
            [r for r in rows if err(r, "estimate") <= 0.03 and err(r, "prior") > 0.1],
            gain,
        )
        choose(
            "Lost at 100 ms",
            [r for r in rows if err(r, "prior") <= 0.1 < err(r, "estimate")],
            lambda r: -gain(r),
        )
        for r in rows:
            if err(r, "prior") <= 0.2 < err(r, "estimate"):
                choose("Lost at 200 ms", [r], gain)
        choose(
            "Protected", [r for r in rows if r["decision"] == "protected"], lambda r: r["trust100"]
        )
        choose(
            "Unresolved",
            [r for r in rows if r["decision"] == "unresolved"],
            lambda r: err(r, "prior"),
        )
    reels = load("reels")
    data = json.dumps(
        dict(
            cases=cases,
            clips=[*reels["clips"], *(k + "-visor" for k in reels["excerpts"]), *reels["excerpts"]],
        ),
        ensure_ascii=False,
        separators=(",", ":"),
    ).replace("<", "\\u003c")
    (T / "Review.html").write_text(
        Path(__file__).with_name("review.html").read_text().replace("/*PAYLOAD*/", data)
    )
    print(len(cases), "examples", len(reels["clips"]), "controls")


if __name__ == "__main__":
    main()
