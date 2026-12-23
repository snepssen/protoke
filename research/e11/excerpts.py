"""Private, original-rate demonstrations. Never write into a source or a prior run."""

import json, subprocess, os, time
from pathlib import Path
import soundfile as sf
from studio import U, R, save
from arrangement import source
from songs import native
from passages import CASES
import acoustic_performance

D = Path(os.environ["E10_DIR"])
A = U / "final/Protoke.app/Contents/MacOS/protokealign"
M = acoustic_performance.discover()


def cut(src, start, length, dest):
    info = sf.info(src)
    sr = info.samplerate
    count = round(length * sr)
    y, _ = sf.read(src, start=round(start * sr), frames=count, dtype="float32")
    assert len(y) == count, (src, len(y), count)
    sf.write(dest, y, sr, subtype="PCM_24")
    return sr


def analyse(name, master, lead, transcript):
    path = U / (name + ".v2.json")
    if not path.exists():
        t = time.monotonic()
        subprocess.run(
            [
                "/usr/bin/time",
                "-l",
                A,
                "perform",
                "--audio",
                master,
                "--stem",
                lead,
                "--model-dir",
                M,
                "--transcript",
                transcript,
                "--cache",
                U / "diagnostic-cache",
                "--output",
                path,
            ],
            check=True,
            stderr=(U / (name + ".cost")).open("w"),
        )
        print(
            name,
            round(time.monotonic() - t, 2),
            len(json.loads(path.read_text())["events"]),
            flush=True,
        )


def main():
    voices = sorted((R / "cache/vocals").glob("Karubi Birthday-*.wav"))
    files = {
        "birthday": voices[0],
        "interrupt": voices[1],
        "lab": D / "lab.wav",
        "spoken": R / "derived/e6-fixtures/takes/phrase-fast.wav",
        "natural": D / "input/MCUR/sing/10.wav",
    }
    cases = {key: CASES[key] for key in ("yodel", "slow", "chant", "eeps", "objections", "lab")}
    cases.update(
        dense=("07", 70, 78),
        overlap=("02", 228, 236),
        chops=("poor", 62, 74),
        birthday=("birthday", 46, 55),
        interrupt=("interrupt", 173, 184),
        natural=("natural", 2, 10),
        spoken=("spoken", 0, 1.1),
    )
    w = native()
    for name, (k, a, b) in cases.items():
        f = dict(master=files[k], lead=files[k]) if k in files else source(k)
        words = (
            [
                dict(text=v["text"], start=v["start"] - a, end=v["end"] - a)
                for v in w.get(k, [])
                if v["start"] >= a and v["end"] <= b
            ]
            if name in ("dense", "overlap")
            else []
        )
        if k == "spoken":
            words = [
                dict(text=v["text"], start=v["start"] / 22050, end=v["end"] / 22050)
                for v in json.loads(files[k].with_suffix(".json").read_text())["words"]
            ]
        tr = U / (name + ".words.json")
        save(tr, words)
        master = U / (name + ".master.wav")
        sr = cut(f["master"], a, b - a, master)
        info = dict(
            id=name,
            key=k,
            masterRate=sr,
            originSample=round(a * sr),
            seconds=b - a,
            lanes=[],
            words=words,
            source="isolated control"
            if k in files
            else "master and registered vocal"
            if k != "poor"
            else "master and cached vocal",
        )
        for role in ["lead", "backing"] if name == "overlap" else ["lead"]:
            audio = U / (name + "." + role + ".wav")
            rate = cut(f[role], a, b - a, audio)
            info["lanes"].append(dict(role=role, rate=rate, originSample=round(a * rate)))
            if role == "backing":
                tr = U / "empty.json"
                save(tr, [])
            analyse(name if role == "lead" else name + ".backing", master, audio, tr)
        save(U / (name + ".clip.json"), info)


if __name__ == "__main__":
    main()
