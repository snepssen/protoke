"""Measure piped Metal rendering separately from display refresh and codec error."""

import os, time, subprocess, json, hashlib
from pathlib import Path
import numpy as np
from studio import U, save


def load(p):
    return json.loads(p.read_text())


def digest(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def pixels(data):
    return np.frombuffer(data, np.uint8).reshape(1080, 1920, 4)[:, :, :3]


def delta(a, b):
    d = np.abs(a.astype(np.int16) - b)
    return dict(max=int(d.max()), mae=float(d.mean()), fractionAbove16=float(np.mean(d > 16)))


def check(tag, cli):
    folder = U / tag
    path = folder / "recipe.json"
    obj = load(path)
    cmd = [cli, path, "--output", "-"]

    def frame(i):
        return pixels(subprocess.check_output(cmd + ["--frame", str(i)], stderr=subprocess.DEVNULL))

    n = 1800

    times = []
    checks = {}
    with subprocess.Popen(
        cmd, stdout=subprocess.PIPE, stderr=(folder / "frames.log").open("w")
    ) as p:
        t = time.perf_counter()
        for i in range(n):
            data = p.stdout.read(1920 * 1080 * 4)
            end = time.perf_counter()
            times.append((end - t) * 1000)
            t = end
            if i in (0, 17, 87, 163, 179, 1539, 1657, 1799):
                checks[i] = pixels(data)
        p.stdout.close()
        p.terminate()
        p.wait(timeout=10)
    exact = {}
    for i, previous in reversed(checks.items()):
        seek = frame(i)
        exact[i] = delta(seek, previous)
        if exact[i]["max"]:
            yy, xx = np.nonzero(np.any(previous != seek, axis=2))
            exact[i]["bounds"] = [int(v) for v in (xx.min(), yy.min(), xx.max(), yy.max())]
            exact[i]["pixels"] = int(len(xx))
    codec = {}
    probes = {}
    for i in (11736, 1539, 3, 3720, 7319, 14280, 8931):
        a = frame(i)
        probes[i] = a
        b = pixels(
            subprocess.check_output(
                [
                    "ffmpeg",
                    "-v",
                    "error",
                    "-ss",
                    str(i / 60),
                    "-i",
                    folder / "full.mp4",
                    "-frames:v",
                    "1",
                    "-pix_fmt",
                    "bgra",
                    "-f",
                    "rawvideo",
                    "-",
                ]
            )
        )
        codec[i] = delta(a, b)
    for layer in obj["layers"]:
        if "asset" in layer:
            layer["asset"] = "visor" if layer["kind"] == "visor" else digest(layer["asset"])
    streams = load(folder / "streams.json")["streams"]
    out = dict(
        **load(folder / "summary.json"),
        frames=int(streams[0]["nb_frames"]),
        ends=[float(v["duration"]) for v in streams],
        seek=exact,
        codec=codec,
        firstMS=times[0],
        ms50_90_95_99=np.percentile(times[1:], [50, 90, 95, 99]).tolist(),
        fps=1000 / np.mean(times[1:]),
        ms=times,
    )
    save(folder / "preview.json", out)
    print(tag, out["fps"], out["ms50_90_95_99"], exact, flush=True)
    return obj, probes


if __name__ == "__main__":
    a, x = check("qualified", os.environ["E10_RENDER"])
    b, y = check("final", U / "final/Protoke.app/Contents/MacOS/protokerender")
    assert a == b
    mask = np.ones((1080, 1920), bool)
    mask[100:640, 530:1390] = False
    outside = {i: delta(x[i][mask], y[i][mask]) for i in x}
    save(
        U / "artwork.json",
        dict(
            identicalNonVisorCompositionAndAssetBytes=True,
            outside=outside,
            whole={i: delta(x[i], y[i]) for i in x},
        ),
    )
    print(outside)
