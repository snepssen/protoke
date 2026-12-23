"""Reveal actual Studio movement beneath foreground art without any project edits."""

import os, subprocess
import native, lyrics_engine
from evidence import T, load, dump


def main():
    native.D = T
    os.environ["E10_RENDER"] = str(T / "Protoke.app/Contents/MacOS/protokerender")
    full = (T / "final/12-visor.ass").read_text()
    results = {}
    for key, (a, b) in load("reels")["excerpts"].items():
        tag = "face-" + key + "-visor"
        (T / (tag + ".ass")).write_text(lyrics_engine.ass_excerpt(full, a, b - a))
        audio = T / (tag + ".wav")
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-y",
                "-ss",
                str(a),
                "-t",
                str(b - a),
                "-i",
                T / "studio-input/Maybe One More.wav",
                audio,
            ],
            check=True,
        )
        native.render(tag, (b - a) * 30, audio, check=True)
        results[key] = load(tag + ".render")
    dump("isolated", results)


if __name__ == "__main__":
    main()
