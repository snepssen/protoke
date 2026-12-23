"""Loopback-only microscope. No project writes, arbitrary paths or network assets."""

import argparse, base64, json, secrets, webbrowser, time
from pathlib import Path
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
from threading import BoundedSemaphore
import soundfile as sf
from scipy import ndimage
import numpy as np
from features import OUT, CFG, spectrum, db, geometry, peaks
from views import enhance
from samples import read
from songs import track, native, infer
from alignment import align
from model import Predictor

HERE = Path(__file__).parent
LANES = ("master", "lead", "backing")
EFFECTS = ("dry", "filter", "dereverb", "noise", "delay", "harmonic", "residual")
LOCK = BoundedSemaphore(2)
TOKEN = secrets.token_urlsafe(24)


@lru_cache(1)
def model():
    return Predictor(OUT / "direct.pt")


@lru_cache(8)
def song(k):
    ann = track(k)
    paths = {name: ann["sources"][name]["path"] for name in LANES}
    infos = [sf.info(f) for f in paths.values()]
    assert all(f.samplerate == ann["masterRate"] for f in infos)
    return dict(
        name=ann["name"],
        rate=ann["masterRate"],
        samples=min(f.frames for f in infos),
        focus=ann["start"],
        paths=paths,
        words=native()[k],
    )


@lru_cache(12)
def processed(k, lane, start, end, fx):
    info = song(k)
    sr = info["rate"]
    a = max(0, start - round(0.35 * sr))
    b = min(info["samples"], end + round(0.35 * sr))
    samples, _ = read(info["paths"][lane], a, b - a)
    return enhance(samples, sr, fx)[start - a : end - a].astype("<f4")


def chunks(k, start, end):
    info = song(k)
    size = CFG["chunkSeconds"] * info["rate"]
    for pos in range(start // size * size, end, size):
        yield pos, min(pos + size, info["samples"])


def audio(k, lane, start, end, fx):
    if fx == "dry":
        return processed(k, lane, start, end, fx)
    # Exact same filter context for the waterfall and selected playback.
    return np.concatenate(
        [
            processed(k, lane, u, v, fx)[max(0, start - u) : end - u]
            for u, v in chunks(k, start, end)
        ]
    )


@lru_cache(12)
def detector_block(k, pos):
    sr = song(k)["rate"]
    return infer(song(k)["paths"]["lead"], pos // sr, CFG["chunkSeconds"], model())[:3]


def encoded(x):
    return base64.b64encode(x.tobytes()).decode()


@lru_cache(6)
def tile(k, start, end, short, long, fx, mode, width):
    started = time.perf_counter()
    info = song(k)
    sr = info["rate"]
    pad = round(sr * 0.21)
    a = max(0, start - pad)
    b = min(info["samples"], end + pad)
    stride = max(1, int(np.ceil((end - start) / width)))
    centres = np.arange(start, end, stride) - a
    rows = []
    for lane, proc, ms in [
        ("master", "dry", 22),
        ("lead", "dry", short),
        ("lead", "dry", long),
        ("backing", "dry", 22),
    ] + ([("lead", fx, short)] if fx != "dry" else []):
        x = audio(k, lane, a, b, proc)
        n, N = geometry(sr, ms)
        # Pad only for display. Limit transient memory even at 88 ms.
        factor = 2 if N < 1024 else 1
        f, p = spectrum(x, sr, ms, centres, factor, mode == "reassigned")
        if len(f) > 640:
            group = int(np.ceil(len(f) / 640))
            p = np.maximum.reduceat(p, np.arange(0, len(f), group), axis=1)
            f = f[::group]
        level = np.clip(np.rint(-2 * db(p)), 0, 255).astype("uint8")
        rows.append(
            dict(
                name=lane if proc == "dry" else proc,
                ms=ms,
                n=n,
                fft=N * factor,
                bins=len(f),
                hz=f[1],
                values=encoded(level),
                stride=stride,
            )
        )
    x = audio(k, "lead", a, b, "dry")
    # Fixed analysis blocks prevent a zoom or pan from changing the level reference.
    blocks = [detector_block(k, u) for u, v in chunks(k, a, b)]
    clock, X, probs = map(np.concatenate, zip(*blocks))
    keep = (clock >= a) & (clock < b)
    t, X, probs = clock[keep] - a, X[keep], probs[keep]
    q = model()
    events = []
    for i, ids in enumerate(peaks(probs[:, :2], q.h, (t[1] - t[0]) / sr)):
        for j in ids:
            if start <= t[j] + a < end:
                events.append([int(t[j] + a), i, round(float(probs[j, i]), 3)])
    words = [
        align(w, t + a, X, probs, sr, q.h)
        for w in info["words"]
        if w["start"] * sr < end and w["end"] * sr > start
    ]
    # Envelope ridges are only hints, never labelled as identified formants.
    ft, env = spectrum(x, sr, 22, t)
    env = ndimage.gaussian_filter1d(db(env), max(1, 140 / ft[1]), axis=1)
    local = (ndimage.maximum_filter1d(env, 7, axis=1) == env) & (ft >= 200) & (ft < 3800)
    lines = []
    for j in np.flatnonzero((t + a >= start) & (t + a <= end)):
        hz = float(X[j, -3] * 500)
        ridges = ft[local[j]][:3].round().tolist() if hz and hz < 300 else []
        lines.append(
            [int(t[j] + a), round(hz, 1), *np.round(probs[j].astype(float), 3).tolist(), ridges]
        )
    # Preserve sample extremes between columns when zoomed out.
    segment = x[start - a : end - a]
    ix = np.arange(0, len(segment), stride)
    wave = np.stack([np.minimum.reduceat(segment, ix), np.maximum.reduceat(segment, ix)], axis=1)
    result = dict(
        start=start,
        end=end,
        rate=sr,
        cols=len(centres),
        rows=rows,
        events=events,
        lines=lines,
        words=words,
        wave=encoded(wave),
        seconds=round(time.perf_counter() - started, 3),
    )
    return json.dumps(result, default=lambda v: v.item(), allow_nan=False).encode()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = urlparse(self.path)
        if (
            not path.path.startswith("/" + TOKEN + "/")
            or self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}"
        ):
            return self.send_error(404)
        endpoint = path.path.split("/")[-1]
        args = {k: v[0] for k, v in parse_qs(path.query).items()}
        typ = "application/json"
        try:
            with LOCK:
                if not endpoint:
                    body = (HERE / "index.html").read_bytes()
                    typ = "text/html; charset=utf-8"
                elif endpoint == "catalog":
                    body = json.dumps(
                        {
                            k: {n: v for n, v in song(k).items() if n not in ("paths", "words")}
                            for k in native()
                        }
                    ).encode()
                else:
                    k = args["k"]
                    if k not in native():
                        raise ValueError()
                    a, b = int(args["a"]), int(args["b"])
                    info = song(k)
                    fx = args["fx"]
                    if (
                        fx not in EFFECTS
                        or not 0 <= a < b <= info["samples"]
                        or b - a > 12 * info["rate"]
                    ):
                        raise ValueError()
                    if endpoint == "audio":
                        lane = args["lane"]
                        if lane not in LANES:
                            raise ValueError()
                        body = audio(k, lane, a, b, fx).tobytes()
                        typ = "application/octet-stream"
                    elif endpoint == "tile":
                        w1, w2 = float(args["short"]), float(args["long"])
                        if w1 not in CFG["windowsMs"] or w2 not in CFG["windowsMs"]:
                            raise ValueError()
                        body = tile(
                            k,
                            a,
                            b,
                            w1,
                            w2,
                            fx,
                            args["mode"],
                            min(1600, max(320, int(args["width"]))),
                        )
                    else:
                        return self.send_error(404)
            self.send_response(200)
            self.send_header("Content-Type", typ)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header(
                "Content-Security-Policy",
                "default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; object-src 'none'; frame-ancestors 'none'",
            )
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (ValueError, KeyError, OverflowError):
            self.send_error(400)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--open", action="store_true")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    model()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    url = f"http://127.0.0.1:{server.server_port}/{TOKEN}/"
    print(url, flush=True)
    if args.open:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        server.server_close()
