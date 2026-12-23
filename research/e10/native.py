"""Frame parity before compression, native Metal throughput and local review proxies."""

import os, subprocess, json, time
from pathlib import Path
import numpy as np
from render_composition import recipe

D = Path(os.environ["E10_DIR"])
W, H, FPS = 960, 540, 30


def render(name, n, audio=None, check=False):
    target = D / (name + ".mp4")
    document = D / (name + ".recipe.json")
    spec = recipe(dict(width=W, height=H), n / FPS, ".", None, face=D / (name + ".ass"), fps=FPS)
    spec["duration"] = n * 1_000_000 // FPS
    spec["layers"][0] = dict(kind="solid", color=[0.019, 0.044, 0.084, 1.0])
    document.write_text(json.dumps(spec))
    cmd = [os.environ["E10_RENDER"], str(document), "--output", "-"]
    metrics = D / (name + ".metal.json")
    ff = [
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "bgra",
        "-s",
        f"{W}x{H}",
        "-r",
        str(FPS),
        "-i",
        "-",
    ]
    if audio:
        ff += ["-i", str(audio), "-c:a", "aac", "-b:a", "160k"]
    ff += [
        "-c:v",
        "libx264",
        "-threads",
        "2",
        "-preset",
        "veryfast",
        "-crf",
        "15",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        str(target),
    ]
    frames = {}
    start = time.monotonic()
    size = W * H * 4
    with (
        subprocess.Popen(cmd + ["--metrics", str(metrics)], stdout=subprocess.PIPE) as pipe,
        subprocess.Popen(ff, stdin=subprocess.PIPE) as out,
    ):
        for i in range(n):
            pixels = pipe.stdout.read(size)
            if len(pixels) != size:
                raise RuntimeError((name, i, len(pixels)))
            if check and i in {0, n // 2, n - 1, 30, 34, 41, 123}:
                frames[i] = pixels
            out.stdin.write(pixels)
        assert not pipe.stdout.read()
        out.stdin.close()
        if pipe.wait() or out.wait():
            raise RuntimeError(name)
    elapsed = time.monotonic() - start
    diffs = {}
    for i, buf in reversed(frames.items()):
        preview = subprocess.check_output(cmd + ["--frame", str(i)], stderr=subprocess.DEVNULL)
        delta = np.abs(np.frombuffer(buf, np.uint8).astype(int) - np.frombuffer(preview, np.uint8))
        diffs[i] = [int(delta.max()), int(np.count_nonzero(delta))]
    row = dict(frames=n, seconds=elapsed, previewDifferences=diffs)
    (D / (name + ".render.json")).write_text(json.dumps(row))
    print(name, row, flush=True)


if __name__ == "__main__":
    for name in ["before", "after"]:
        render(name, 168, check=True)
