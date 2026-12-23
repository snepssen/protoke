"""Reproject saved evidence with the actual read-only profile. Extract full export details separately."""

import os, subprocess
import face_render, performance_evidence, native
from studio import profile
from pairs import load
from evidence import T, U, dump


def main():
    name, dials = profile()
    native.D = T
    os.environ["E10_RENDER"] = str(T / "Protoke.app/Contents/MacOS/protokerender")
    results = {}
    for path in sorted(U.glob("*.clip.json")):
        meta = load(path)
        key = meta["id"]
        tag = "face-" + key
        voice = performance_evidence.project(load(U / (key + ".v2.json")), True)
        assert voice
        doc, *_ = face_render.build_face_ass(
            meta["words"],
            meta["seconds"],
            colour="#39DAE5",
            scale=0.78,
            placement="center",
            style="matrix",
            columns=54,
            glow=True,
            dials=dials,
            motion=dials["motion"],
            tempo=110,
            vocals=voice,
        )
        assert doc == (U / (key + "-after.ass")).read_text(), key
        (T / (tag + ".ass")).write_text(doc)
        native.render(tag, round(meta["seconds"] * 30), U / (key + ".master.wav"), True)
        results[key] = load(T / (tag + ".render.json"))
    excerpts = dict(
        intro=(3, 9),
        verse=(25, 34),
        firework=(121, 125),
        pseudo=(178, 189),
        repeats=(195, 205),
        settle=(235, 243),
        seek=(28, 32),
    )
    for key, (a, b) in excerpts.items():
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-y",
                "-ss",
                str(a),
                "-i",
                T / "final/full.mp4",
                "-t",
                str(b - a),
                "-vf",
                "scale=960:540",
                "-c:v",
                "libx264",
                "-threads",
                "3",
                "-crf",
                "16",
                "-c:a",
                "aac",
                "-movflags",
                "+faststart",
                T / ("face-" + key + ".mp4"),
            ],
            check=True,
        )
    dump("reels", dict(name=name, clips=results, excerpts=excerpts))


if __name__ == "__main__":
    main()
