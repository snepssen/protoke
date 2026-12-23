"""Show occluded visor motion independently without disturbing protected foreground art."""

import os
import lyrics_engine
import native
from studio import U
from pairs import FULL, pair


def main():
    native.D = U
    old = os.environ["E10_RENDER"]
    for k, (a, b) in FULL.items():
        targets = []
        for tag in ("qualified", "final"):
            os.environ["E10_RENDER"] = (
                old
                if tag == "qualified"
                else str(U / "final/Protoke.app/Contents/MacOS/protokerender")
            )
            name = k + "-" + tag
            ass = lyrics_engine.ass_excerpt((U / tag / "12-visor.ass").read_text(), a, b - a)
            (U / (name + ".ass")).write_text(ass)
            audio = U / (k + ".master.wav")
            if not audio.exists():
                import subprocess

                subprocess.run(
                    [
                        "ffmpeg",
                        "-nostdin",
                        "-v",
                        "error",
                        "-ss",
                        str(a),
                        "-t",
                        str(b - a),
                        "-i",
                        U / "studio-input/Maybe One More.wav",
                        audio,
                    ],
                    check=True,
                )
            native.render(name, (b - a) * 30, audio, check=True)
            targets.append(U / (name + ".mp4"))
        pair(k + "-visor", targets, b - a)


if __name__ == "__main__":
    main()
