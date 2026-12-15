"""E6a: practical music-model inference — memory, windowing and seams.

`one`   runs a single configuration in this process and prints a JSON line:
        load / feature / inference timings (cold = first window incl. session warm-up, warm = the rest),
        peak resident memory at checkpoints (ru_maxrss), resident memory after inference (ps),
        and writes the log-posteriors (and optional F0/voicing/VAD from the final hidden state).
`sweep` launches `one` in fresh subprocesses for every configuration so peaks do not mix.

Window policy: total window W seconds = centre + 2 × context. Each window's centre frames are kept
("crop"), or overlapping frames are cross-faded in log-probability space ("blend", linear ramps over
the context region).  ONNX Runtime arena and memory-pattern options are switchable.
"""

import argparse
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e5_grapheme as g  # noqa: E402  (also appends the research package folder)

HIDDEN = "/encoder/encoder/layers.23/final_layer_norm/LayerNormalization_output_0"
PY = sys.executable


def peak_mb():
    return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e6  # bytes on macOS


def rss_mb():
    out = subprocess.run(["ps", "-o", "rss=", "-p", str(os.getpid())], capture_output=True, text=True).stdout
    return int(out.strip()) / 1e3


def graph(precision, hidden):
    import onnx
    name = {"int8": "aligner-int8.onnx", "fp16": "aligner-fp16.onnx", "fp32": "aligner-fp32.onnx"}[precision]
    path = g.MUSIC / name
    if not hidden:
        return path
    out = path.with_name(path.stem + "-hidden.onnx")
    if not out.exists():
        m = onnx.load(str(path), load_external_data=False)
        m.graph.output.append(onnx.helper.make_tensor_value_info(HIDDEN, onnx.TensorProto.FLOAT, None))
        onnx.save(m, str(out))
    return out


def plan(n, total, ctx):
    """(a, b, keep0, keep1) in samples."""
    centre = int((total - 2 * ctx) * g.RATE)
    c = int(ctx * g.RATE)
    out, s = [], 0
    while True:
        a, b = max(0, s - c), min(n, s + centre + c)
        out.append((a, b, s, min(n, s + centre)))
        if s + centre >= n:
            return out
        s += centre


def run(args):
    import onnxruntime as ort
    t0 = time.time()
    so = ort.SessionOptions()
    so.intra_op_num_threads = args.threads
    so.enable_cpu_mem_arena = args.arena == "on"
    so.enable_mem_pattern = args.arena == "on"
    sess = ort.InferenceSession(str(graph(args.precision, args.hidden)), so, providers=["CPUExecutionProvider"])
    fe = g.extractor()
    t_load = time.time() - t0
    p_load = peak_mb()
    x = g.load16k(args.audio, args.start, args.duration)
    n = len(x)
    T = n // g.HOP
    V = len(json.loads((g.MUSIC / "vocab.json").read_text()))
    acc = np.zeros((T + 1, V), np.float32)
    wsum = np.zeros(T + 1, np.float32)
    aux = {} if args.hidden else None
    if args.hidden:
        from safetensors.numpy import load_file
        heads = load_file(str(g.MUSIC_SRC / "aux_heads.safetensors"))
        aux = {"vad": np.zeros(T + 1, np.float32), "voicing": np.zeros(T + 1, np.float32), "f0_hz": np.zeros(T + 1, np.float32)}
        if args.save_hidden:
            aux["hidden"] = np.zeros((T + 1, 1024), np.float32)
    t_feat = t_inf = 0.0
    cold = None
    ctxf = int(args.ctx * g.RATE) // g.HOP
    for idx, (a, b, k0, k1) in enumerate(plan(n, args.window, args.ctx)):
        s = time.time()
        f = fe(x[a:b], sampling_rate=g.RATE, return_tensors="np")
        feats, mask = f["input_features"].astype(np.float32), f["attention_mask"].astype(np.int64)
        t_feat += time.time() - s
        s = time.time()
        res = sess.run(None, {"features": feats, "attention_mask": mask})
        dt = time.time() - s
        t_inf += dt
        cold = dt if cold is None else cold
        lp = res[0][0]
        fa = a // g.HOP
        L = min(len(lp), T + 1 - fa)
        lp = lp[:L]
        if args.merge == "crop":
            f0, f1 = (k0 - a) // g.HOP, min(L, (k1 - a) // g.HOP)
            w = np.zeros(L, np.float32)
            w[f0:f1] = 1
        else:  # linear cross-fade over the context on both sides (edges of the song keep full weight)
            w = np.ones(L, np.float32)
            if a > 0:
                r = min(2 * ctxf, L)
                w[:r] = np.linspace(0.0, 1.0, r, endpoint=False) + 0.5 / r
            if b < n:
                r = min(2 * ctxf, L)
                w[L - r:] = np.minimum(w[L - r:], np.linspace(1.0, 0.0, r, endpoint=False) - 0.5 / r + 1.0 / r)
        acc[fa:fa + L] += w[:, None] * lp
        wsum[fa:fa + L] += w
        if args.hidden:
            h = res[1][0][:L]
            vad = h @ heads["vad.weight"].T + heads["vad.bias"]
            f0o = h @ heads["f0.weight"].T + heads["f0.bias"]
            hz = 10 * 2 ** ((20 * (f0o[:, 1:].argmax(1) + 1) + 1997.38) / 1200)
            for key, v in (("vad", vad[:, 0]), ("voicing", f0o[:, 0]), ("f0_hz", hz)):
                aux[key][fa:fa + L] += w * v
            if args.save_hidden:
                aux["hidden"][fa:fa + L] += w[:, None] * h
        del res, lp, feats
    keep = wsum > 0
    acc[keep] /= wsum[keep][:, None]
    acc = acc[:T]
    out = {"config": {k: (str(v) if isinstance(v, Path) else v) for k, v in vars(args).items() if k != "cmd"},
           "audio_s": round(n / g.RATE, 2), "windows": len(plan(n, args.window, args.ctx)),
           "load_s": round(t_load, 2), "feature_s": round(t_feat, 2), "inference_s": round(t_inf, 2),
           "cold_window_s": round(cold, 2), "peak_after_load_mb": round(p_load), "peak_mb": round(peak_mb()),
           "rss_after_mb": round(rss_mb())}
    del sess
    import gc
    gc.collect()
    out["rss_after_release_mb"] = round(rss_mb())
    if args.out:
        meta = {"model": "music", "precision": args.precision, "labels": None, "frame_hop_s": g.HOP / g.RATE,
                "frame0_master_s": args.origin, "window_s": args.window, "context_s": args.ctx, "merge": args.merge,
                "source": args.source, "excerpt": args.excerpt}
        labels = [None] * V
        for k, v in json.loads((g.MUSIC / "vocab.json").read_text()).items():
            labels[v] = k
        meta.update(labels=labels, blank=0, separator=json.loads((g.MUSIC / "vocab.json").read_text())["|"])
        extra = {}
        for k, v in (aux or {}).items():
            v = v[:T] / np.where(wsum[:T] > 0, wsum[:T], 1)[(...,) + (None,) * (v.ndim - 1)]
            extra[k] = v.astype(np.float16) if k == "hidden" else v
        np.savez_compressed(args.out, logprobs=acc.astype(np.float16), meta=json.dumps(meta), **extra)
    print(json.dumps(out))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("one")
    a.add_argument("--audio", type=Path, required=True)
    a.add_argument("--start", type=float)
    a.add_argument("--duration", type=float)
    a.add_argument("--precision", default="int8")
    a.add_argument("--window", type=float, default=34.0)
    a.add_argument("--ctx", type=float, default=2.0)
    a.add_argument("--merge", choices=("crop", "blend"), default="crop")
    a.add_argument("--arena", choices=("on", "off"), default="on")
    a.add_argument("--threads", type=int, default=4)
    a.add_argument("--hidden", action="store_true")
    a.add_argument("--save-hidden", action="store_true", help="also store the final hidden states (with --hidden)")
    a.add_argument("--out", type=Path)
    a.add_argument("--origin", type=float, default=0.0)
    a.add_argument("--source", default="master")
    a.add_argument("--excerpt", default="")
    args = p.parse_args()
    run(args)


if __name__ == "__main__":
    main()
