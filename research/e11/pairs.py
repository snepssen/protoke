"""Private Matrix review reels. Render each entire clip before any out-of-order seek."""

import os, sys, subprocess, json
from pathlib import Path

if sys.argv[1:] == ["legacy"]:
    sys.path.insert(0, str(Path(os.environ["E10_RENDER"]).parents[1] / "Resources/Backend"))
import face_audio, face_render
from studio import U, profile
import native


def load(p):
    return json.loads(p.read_text())


def make_ass(old):
    name, dials = profile()
    print(name, face_render.__file__, flush=True)
    for path in sorted(U.glob("*.clip.json")):
        meta = load(path)
        key = meta["id"]
        if old:
            voice = face_audio.VocalTrack.measure(
                U / (key + ".lead.wav"),
                "ffmpeg",
                isolated=True,
                threshold=face_audio.STEM_THRESHOLD,
            )
        else:
            import performance_evidence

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
        (U / (key + ("-before" if old else "-after") + ".ass")).write_text(doc)


def pair(key, files, length, start=0):
    args = ["ffmpeg", "-nostdin", "-v", "error", "-y"]
    for path in files:
        args += ["-ss", str(start), "-t", str(length), "-i", path]
    args += [
        "-filter_complex",
        "[0:v]fps=30,scale=960:540[a];[1:v]fps=30,scale=960:540[b];[a][b]hstack=inputs=2:shortest=1[v]",
        "-map",
        "[v]",
        "-map",
        "1:a:0",
        "-c:a",
        "aac",
        "-b:a",
        "160k",
        "-c:v",
        "libx264",
        "-preset",
        "veryfast",
        "-threads",
        "3",
        "-crf",
        "15",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        U / (key + ".mp4"),
    ]
    subprocess.run(args, check=True)
    print(key, "paired", flush=True)


FULL = {
    "intro": (3, 9),
    "verse": (25, 34),
    "firework": (121, 125),
    "repeats": (195, 205),
    "settle": (235, 243),
}


def main():
    if sys.argv[1:] == ["legacy"]:
        make_ass(True)
        return
    subprocess.run([sys.executable, __file__, "legacy"], check=True)
    make_ass(False)
    native.D = U
    old = os.environ["E10_RENDER"]
    for p in sorted(U.glob("*.clip.json")):
        meta = load(p)
        key = meta["id"]
        targets = []
        for version in ["before", "after"]:
            os.environ["E10_RENDER"] = (
                old
                if version == "before"
                else str(U / "final/Protoke.app/Contents/MacOS/protokerender")
            )
            tag = key + "-" + version
            if not (U / (tag + ".render.json")).exists():
                native.render(
                    tag, round(meta["seconds"] * 30), U / (key + ".master.wav"), check=True
                )
            targets.append(U / (tag + ".mp4"))
        pair(key, targets, meta["seconds"])
    for key, (a, b) in FULL.items():
        pair(key, [U / f / "full.mp4" for f in ("qualified", "final")], b - a, a)


if __name__ == "__main__":
    main()
