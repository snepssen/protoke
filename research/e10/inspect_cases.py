"""Generate a file-openable review deck, optionally paired with the original E9 server."""

import json, sys, webbrowser, io, base64
from pathlib import Path
import numpy as np
import soundfile as sf
from features import OUT
from continuity import D
from passages import SR, CASES


def load(file):
    return json.loads((D / (file + ".json")).read_text())


def case(name, k, a, b):
    src = "lab" if name in ("geometry", "reduced") else name
    d = dict(np.load(D / (src + ".npz")))
    n = 1280
    frames = load(name + ".frames")["frames"]
    step = np.linspace(0, len(d["t"]) - 1, n).astype(int)
    waveform = [round(float(abs(row).max()), 4) for row in np.array_split(d["y"], n)]

    def curve(x):
        return np.round(x[step].astype(float), 3).tolist()

    events = {key: np.round(d[key] / SR, 5).tolist() for key in ("on", "off", "old", "oldOff")}
    return dict(
        song=k,
        a=a,
        b=b,
        wave=waveform,
        frames=frames,
        hz=curve(d["hz"]),
        cont=curve(d["z"][:, 5]),
        fric=curve(d["z"][:, 4]),
        attack=curve(d["z"][:, 0]),
        back=curve(d["back"]),
        **events,
    )


def build():
    cases = {name: case(name, *row) for name, row in CASES.items()}
    for key in ("geometry", "reduced"):
        cases[key] = case(key, *CASES["lab"])
    queue = []
    for name, row in list(cases.items())[:7]:
        best = (0, 0)
        for t in np.arange(0, row["b"] - row["a"] - 1, 0.25):
            absent = [
                x
                for x in row["old"]
                if t <= x < t + 1 and min((abs(x - y) for y in row["on"]), default=1) > 0.03
            ]
            best = max(best, (len(absent), float(t)))
        queue.append([*best, name])
    paths = [w for w in load("paths") if len(w["paths"]) > 1]
    for w in paths:
        f, start = w["clip"].split(":")
        origin = int(start) * w["rate"]
        first = w["paths"][0]["links"]
        left = min(r["span"][0] for r in first if r["span"]) - round(0.1 * w["rate"])
        right = max(r["span"][1] for r in first if r["span"]) + round(0.1 * w["rate"])
        file = next(
            root / "input" / (f + ".wav")
            for root in (OUT, D)
            if (root / "input" / (f + ".wav")).exists()
        )
        y, sr = sf.read(file, start=origin + left, frames=right - left)
        buf = io.BytesIO()
        sf.write(buf, y, sr, format="WAV")
        w["audio"] = base64.b64encode(buf.getvalue()).decode()
        w["offset"] = int(start)
        for trial in load("bridge"):
            if trial["clip"] == w["clip"] and w["word"] == "p|u|l|i|ng":
                edges = trial["estimated"]
                w["bridge"] = dict(
                    valid=trial["within30"],
                    links=[
                        dict(letters=g, span=[round(sr * a), round(sr * b)])
                        for g, a, b in zip(w["word"].split("|"), edges, edges[1:])
                    ],
                )
        seq = []
        for line in file.with_suffix(".txt").read_text().splitlines():
            a, b, g = line.split()[:3]
            if g in ("sp", "sil"):
                if seq and abs(seq[0][0] - int(start) - w["start"]) < 1e-6:
                    break
                seq = []
            else:
                seq.append([float(a), float(b)])
        assert len(seq) == len(w["word"].split("|"))
        for path in w["paths"]:
            cursor = 0
            valid = [False] * len(seq)
            for link in path["links"]:
                g = link["letters"]
                groups = w["word"].split("|")
                for i, letters in enumerate(groups):
                    if g == letters and cursor == len("".join(groups[:i])) and link["span"]:
                        valid[i] = bool(
                            max(abs(np.array(link["span"]) / sr + int(start) - seq[i])) <= 0.03
                        )
                cursor += len(g)
            path["valid"] = valid
    paths.sort(
        key=lambda w: (not w["word"].startswith("p|"), -abs(sum(w["anchor"]) - sum(w["E9"])))
    )
    payload = dict(
        cases=cases, queue=sorted(queue, reverse=True)[:3], paths=paths, chant=load("chant")
    )
    page = (
        Path(__file__)
        .with_name("review.html")
        .read_text()
        .replace("E10_PAYLOAD", json.dumps(payload, separators=(",", ":")).replace("</", "<\\/"))
    )
    (D / "Review.html").write_text(page)


def serve():
    import microscope as lab

    class Handler(lab.Handler):
        def do_GET(self):
            path = lab.urlparse(self.path)
            if (
                path.path == "/" + lab.TOKEN + "/detail"
                and self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}"
            ):
                page = (
                    (lab.HERE / "index.html")
                    .read_text()
                    .replace(
                        'pick("07", 36.55);',
                        'const q=new URLSearchParams(location.search);pick(q.get("song"),Number(q.get("time")));',
                    )
                )
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Referrer-Policy", "no-referrer")
                self.end_headers()
                self.wfile.write(page.encode())
            else:
                super().do_GET()

    server = lab.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    url = (D / "Review.html").resolve().as_uri() + "#" + str(server.server_port) + "/" + lab.TOKEN
    print(url, flush=True)
    if "--open" in sys.argv:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    if "--serve" in sys.argv:
        serve()
    else:
        build()
