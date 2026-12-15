"""E5b: lyrics-independent grapheme evidence from character CTC models.

Models (pinned revisions, local files under Research/Protoke/models):
  music  w2v-BERT 2.0 music-lyrics CTC (MIT), ONNX exports by redbaty/ytm-lyrics-aligner
         (int8 / fp16 / fp32; 921 tokens, 0 = blank, '|' = word separator and filler)
  speech facebook/wav2vec2-base-960h (Apache-2.0), 32 tokens, English letters, speech-trained

Each run stores per-frame log-probabilities (float16, 50 Hz) with provenance:
model id, revision, precision, frontend, window policy, audio source, sample origin
on the master clock and frame-time mapping.  Optionally the music model's last hidden
state (fp32 graph with an added output) and its auxiliary vocal-activity and F0 heads.

Subcommands:
  parity   frontend golden check and int8/fp16/fp32 agreement
  extract  evidence for every E3 excerpt and source
"""

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

# research-only packages (transformers, safetensors) live outside the app environment; appended so the
# app's numpy/torch take precedence
sys.path.append("/Volumes/Claude-Development/Research/Protoke/pylib")

MODELS = Path("/Volumes/Claude-Development/Research/Protoke/models")
MUSIC = MODELS / "redbaty_ytm-lyrics-aligner/5a75dac46091289a9040ac88fca5cf288ea85699"
MUSIC_SRC = MODELS / "mrfakename_w2v-bert-2.0-music-lyrics-ctc/1be91455793f86de803ac0707303a0998e423ce1"
SPEECH = MODELS / "facebook_wav2vec2-base-960h/22aad52d435eb6dbaf354bdad9b0da84ce7d6156"
DERIVED = Path("/Volumes/Claude-Development/Research/Protoke/derived")
RATE = 16000
HOP = 320  # 20 ms frames for both models
WIN, CTX = 30.0, 2.0


def load16k(path, start=None, duration=None):
    info = sf.info(str(path))
    kw = {}
    if start is not None:
        kw = {"start": int(round(start * info.samplerate)), "frames": int(round(duration * info.samplerate))}
    x, sr = sf.read(str(path), dtype="float32", always_2d=True, **kw)
    x = x.mean(1)
    if sr != RATE:
        g = np.gcd(sr, RATE)
        x = resample_poly(x, RATE // g, sr // g).astype(np.float32)
    return x


def extractor():
    from transformers import SeamlessM4TFeatureExtractor
    cfg = json.loads((MUSIC_SRC / "preprocessor_config.json").read_text())
    cfg = {k: v for k, v in cfg.items() if k not in ("feature_extractor_type", "processor_class")}
    return SeamlessM4TFeatureExtractor(**cfg)


def windows(n):
    """(start, end, keep_from, keep_to) in samples: 30 s windows, 2 s context, centre kept."""
    step = int((WIN - 2 * CTX) * RATE)
    out, s = [], 0
    while True:
        a = max(0, s - int(CTX * RATE))
        b = min(n, s + step + int(CTX * RATE))
        out.append((a, b, s, min(n, s + step)))
        if s + step >= n:
            return out
        s += step


class Music:
    def __init__(self, precision="int8", hidden=False):
        import onnxruntime as ort
        self.precision = precision
        name = {"int8": "aligner-int8.onnx", "fp16": "aligner-fp16.onnx", "fp32": "aligner-fp32.onnx"}[precision]
        path = MUSIC / name
        if hidden:
            path = self._with_hidden(path)
        so = ort.SessionOptions()
        so.intra_op_num_threads = 4
        self.sess = ort.InferenceSession(str(path), so, providers=["CPUExecutionProvider"])
        self.outputs = [o.name for o in self.sess.get_outputs()]
        self.fe = extractor()
        self.vocab = json.loads((MUSIC / "vocab.json").read_text())
        self.labels = [None] * len(self.vocab)
        for k, v in self.vocab.items():
            self.labels[v] = k
        self.blank, self.sep = 0, self.vocab["|"]
        self.aux = None
        if hidden:
            from safetensors.numpy import load_file
            self.aux = load_file(str(MUSIC_SRC / "aux_heads.safetensors"))

    @staticmethod
    def _with_hidden(path):
        """fp32 graph with the lm-head input exposed as an extra output (no weights changed)."""
        import onnx
        out = path.with_name(path.stem + "-hidden.onnx")
        if out.exists():
            return out
        m = onnx.load(str(path), load_external_data=False)
        g = m.graph
        prod = {o: n for n in g.node for o in n.output}
        node = prod[g.output[0].name]
        while node.op_type not in ("MatMul", "Gemm"):  # walk back LogSoftmax -> Add -> MatMul
            node = prod[next(i for i in node.input if i in prod)]
        h = next(i for i in node.input if i in prod)
        g.output.append(onnx.helper.make_tensor_value_info(h, onnx.TensorProto.FLOAT, None))
        onnx.save(m, str(out))  # external data stays in the original .data file (same directory)
        return out

    def features(self, x):
        f = self.fe(x, sampling_rate=RATE, return_tensors="np")
        return f["input_features"].astype(np.float32), f["attention_mask"].astype(np.int64)

    def run(self, x):
        lps, hids = [], []
        for a, b, k0, k1 in windows(len(x)):
            feats, mask = self.features(x[a:b])
            res = self.sess.run(None, {"features": feats, "attention_mask": mask})
            lp = res[0][0]
            f0, f1 = (k0 - a) // HOP, (k1 - a) // HOP
            lps.append(lp[f0:f1])
            if len(res) > 1:
                hids.append(res[1][0][f0:f1])
        lp = np.concatenate(lps)
        hid = np.concatenate(hids) if hids else None
        return lp, hid

    def heads(self, hid):
        a = self.aux
        vad = hid @ a["vad.weight"].T + a["vad.bias"]
        f0 = hid @ a["f0.weight"].T + a["f0.bias"]
        voicing = f0[:, 0]
        b = f0[:, 1:].argmax(1) + 1
        hz = 10 * 2 ** ((20 * b + 1997.38) / 1200)
        return vad[:, 0], voicing, hz


class Speech:
    precision = "fp32"

    def __init__(self):
        import torch
        from transformers import Wav2Vec2ForCTC
        torch.set_num_threads(4)
        self.torch = torch
        self.model = Wav2Vec2ForCTC.from_pretrained(str(SPEECH)).eval()
        self.vocab = json.loads((SPEECH / "vocab.json").read_text())
        self.labels = [None] * len(self.vocab)
        for k, v in self.vocab.items():
            self.labels[v] = k
        self.blank, self.sep = self.vocab["<pad>"], self.vocab["|"]

    def run(self, x):
        lps = []
        for a, b, k0, k1 in windows(len(x)):
            seg = x[a:b]
            seg = (seg - seg.mean()) / (seg.std() + 1e-7)
            with self.torch.no_grad():
                logits = self.model(self.torch.from_numpy(seg)[None]).logits[0]
            lp = self.torch.log_softmax(logits, -1).numpy()
            f0, f1 = (k0 - a) // HOP, (k1 - a) // HOP
            lps.append(lp[f0:f1])
        return np.concatenate(lps), None


def greedy(lp, labels, blank, sep, t0=0.0):
    """Greedy CTC words with frame times; also returns the uncollapsed frame labels."""
    ids = lp.argmax(1)
    words, cur, start, prev = [], "", None, -1
    for t, i in enumerate(ids):
        if i != prev and i != blank:
            if i == sep:
                if cur:
                    words.append({"text": cur, "start": t0 + start * HOP / RATE, "end": t0 + t * HOP / RATE})
                cur, start = "", None
            else:
                cur += labels[i]
                start = t if start is None else start
        if i not in (blank, sep) and start is not None:
            last = t
        prev = i
    if cur:
        words.append({"text": cur, "start": t0 + start * HOP / RATE, "end": t0 + len(ids) * HOP / RATE})
    return words, ids


def parity(args):
    m = Music("int8")
    g = json.loads((MUSIC / "frontend-golden.json").read_text())
    feats, _ = m.features(np.asarray(g["input"], dtype=np.float32))
    ref = np.asarray(g["features"], dtype=np.float32).reshape(g["shape"])
    d = np.abs(feats[0] - ref)
    rep = {"frontend": {"shape": list(feats[0].shape), "golden_shape": g["shape"], "max_abs": float(d.max()),
                        "mean_abs": float(d.mean())}}
    x = load16k(args.audio, args.start, args.duration)
    res = {}
    for p in ("fp32", "fp16", "int8"):
        mm = m if p == "int8" else Music(p)
        t0 = time.time()
        lp, _ = mm.run(x)
        res[p] = (lp, time.time() - t0)
    base = res["fp32"][0]
    for p, (lp, sec) in res.items():
        w, _ = greedy(lp, m.labels, m.blank, m.sep)
        rep[p] = {"seconds": round(sec, 1), "frames": len(lp),
                  "argmax_agreement_vs_fp32": float((lp.argmax(1) == base.argmax(1)).mean()),
                  "mean_abs_logprob_diff_vs_fp32": float(np.abs(np.exp(lp) - np.exp(base)).sum(1).mean() / 2),
                  "greedy": " ".join(x["text"] for x in w)}
    print(json.dumps(rep, indent=1, ensure_ascii=False))
    args.out.write_text(json.dumps(rep, indent=1, ensure_ascii=False))


def extract(args):
    import glob
    anns = {Path(p).parent.name[:2]: json.loads(Path(p).read_text())
            for p in glob.glob(str(args.corpus / "0[1-8]*" / "*.annotations.json"))}
    model = Music(args.precision, hidden=args.hidden) if args.model == "music" else Speech()
    args.out.mkdir(parents=True, exist_ok=True)
    for k, ann in sorted(anns.items()):
        cut = next((DERIVED / "e4").glob(f"{k}*"))
        origin = ann["start"] - 5.0
        for source in args.sources:
            dest = args.out / f"{k}-{source}-{args.model}-{model.precision}{'-hidden' if args.hidden else ''}.npz"
            if dest.exists():
                continue
            wav = cut / f"{source}.wav" if source != "separated" else next((cut / "separated").glob("*.wav"))
            x = load16k(wav)
            t0 = time.time()
            lp, hid = model.run(x)
            sec = time.time() - t0
            meta = {"model": args.model, "precision": model.precision, "labels": model.labels,
                    "blank": model.blank, "separator": model.sep, "frame_hop_s": HOP / RATE,
                    "frame0_master_s": origin, "window_s": WIN, "context_s": CTX, "audio": str(wav),
                    "audio_sha256": hashlib.sha256(wav.read_bytes()).hexdigest(), "source": source,
                    "excerpt": k, "seconds": round(sec, 2), "lyrics_used": False}
            extra = {}
            if hid is not None:
                vad, voicing, hz = model.heads(hid)
                extra = {"hidden": hid.astype(np.float16), "vad": vad.astype(np.float32),
                         "voicing": voicing.astype(np.float32), "f0_hz": hz.astype(np.float32)}
            np.savez_compressed(dest, logprobs=lp.astype(np.float16), meta=json.dumps(meta), **extra)
            print(f"{k} {source} {args.model}/{model.precision}: {len(lp)} frames, {sec:.1f} s", file=sys.stderr)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("parity")
    a.add_argument("--audio", type=Path, required=True)
    a.add_argument("--start", type=float)
    a.add_argument("--duration", type=float)
    a.add_argument("--out", type=Path, required=True)
    b = sub.add_parser("extract")
    b.add_argument("--corpus", type=Path, required=True)
    b.add_argument("--out", type=Path, required=True)
    b.add_argument("--model", choices=("music", "speech"), required=True)
    b.add_argument("--precision", default="int8")
    b.add_argument("--hidden", action="store_true")
    b.add_argument("--sources", nargs="+", default=["master", "lead", "backing"])
    args = p.parse_args()
    parity(args) if args.cmd == "parity" else extract(args)


if __name__ == "__main__":
    main()
