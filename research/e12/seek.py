"""Reproduce E11 frame 1799 and compare nearby playback history against cold seeks."""

import os, json, subprocess, sys
from pathlib import Path
import numpy as np
from frames import pixels, delta
from studio import U, save

T = Path(os.environ["E12_DIR"])


def check(cli, label, mode):
    doc = json.loads((U / "final/recipe.json").read_text())
    text = doc["layers"][-1]
    assert text["kind"] == "text"
    if mode != "full":
        doc["layers"] = [doc["layers"][0], text]
    if mode == "static":
        text.pop("routes")
    path = T / (label + "-" + mode + ".json")
    save(path, doc)
    cmd = [cli, path, "--output", "-"]
    points = [1539, 1657, 1795, 1798, 1799, 1800, 1802, 1810]
    seq = {}
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as reader:
        for i in range(max(points) + 1):
            b = reader.stdout.read(1920 * 1080 * 4)
            assert len(b) == 1920 * 1080 * 4
            if i in points:
                seq[i] = pixels(b)
        reader.stdout.close()
        reader.terminate()
        reader.wait(timeout=15)
    result = {}
    for i, buf in reversed(seq.items()):
        direct = pixels(
            subprocess.check_output(cmd + ["--frame", str(i)], stderr=subprocess.DEVNULL)
        )
        d = delta(buf, direct)
        yy, xx = np.nonzero(np.any(buf != direct, axis=2))
        d["pixels"] = len(xx)
        if len(xx):
            d["bounds"] = list(map(int, [min(xx), min(yy), max(xx), max(yy)]))
            d["rows"] = np.unique(yy).tolist()[:20]
        result[i] = d
    save(path.with_suffix(".metrics.json"), result)
    print(label, mode, result[1799], flush=True)
    if label == "fixed":
        assert not any(d["pixels"] for d in result.values()), result


if __name__ == "__main__":
    for mode in sys.argv[3:]:
        check(sys.argv[1], sys.argv[2], mode)
