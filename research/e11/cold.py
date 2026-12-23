"""Measure the bundled native pass with fresh posteriors and an already recognised transcript."""

from studio import U, save
from pairs import load
import acoustic_performance as p
import track_assets, lyrics_engine
import subprocess
from pathlib import Path
import tempfile


def main():
    folder = U / "studio-input"
    master = folder / "Maybe One More.wav"
    lead = folder / "Maybe One More_(Vocals).wav"
    raw = lyrics_engine.load_words(load(U / "final/track.json")["rawTranscript"])
    lines = track_assets.clean_reference_lines(
        track_assets.parse_track_lyrics(str(master.with_suffix(".md")))["lines"]
    )
    text = U / "reference.txt"
    text.write_text("\n".join(lines))
    save(U / "raw.json", [dict(text=r["text"], start=r["start"], end=r["end"]) for r in raw])
    with tempfile.TemporaryDirectory(dir=U) as d:
        path = U / "cold.json"
        subprocess.run(
            [
                "/usr/bin/time",
                "-l",
                U / "final/Protoke.app/Contents/MacOS/protokealign",
                "perform",
                "--audio",
                master,
                "--stem",
                lead,
                "--model-dir",
                p.discover(),
                "--lyrics",
                text,
                "--transcript",
                U / "raw.json",
                "--cache",
                d,
                "--output",
                path,
            ],
            check=True,
            stderr=(U / "cold.cost").open("w"),
        )
        current = load(path)
        old = load(U / "timeline.json")["observations"]
        save(
            U / "cold-metrics.json",
            dict(
                cost=current["cost"],
                posteriorBytes=sum(f.stat().st_size for f in Path(d).glob("*")),
                same={
                    key: current[key] == old[key]
                    for key in ("words", "events", "channels", "repetitions", "sampleRate")
                },
            ),
        )


if __name__ == "__main__":
    main()
