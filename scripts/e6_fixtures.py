"""E6g: controlled fixtures from Voice Forge takes, with exact sample provenance.

Every fixture is a folder with lead.wav, backing.wav, master.wav (22.05 kHz mono float) and
fixture.json listing events on the fixture's sample clock:
  kind       word | partial | repeat | vocalise | unvoiced | echo | leak
  lane       lead | backing
  boundary   "edit" when the boundary is a digital edit point we made (exact), or "synthesis" when it
             comes from Piper's token schedule (256-sample frames, ~11.6 ms; not a measured acoustic edge)
  source     take id and source sample range, operation (copy, pitch, stretch, gain, filter, ...)
  group      repetition group id for repeated fragments
The master adds a deterministic synthetic music bed (kick, hat, low pad) to selected fixtures.
Fixtures are technical tests; they do not establish generalisation to sung Suno vocals.
"""

import argparse
import json
from pathlib import Path

import librosa
import numpy as np
import soundfile as sf
from scipy.signal import butter, sosfilt

SR = 22050


class Take:
    def __init__(self, d, tid):
        self.meta = json.loads((d / f"{tid}.json").read_text())
        self.x, sr = sf.read(str(d / f"{tid}.wav"), dtype="float32")
        assert sr == SR
        self.id = tid

    def word(self, i):
        w = self.meta["words"][i]
        return w["start"], w["end"]

    def tokens(self, i):
        return [t for t in self.meta["tokens"] if t["word"] == i]


class Builder:
    def __init__(self, name):
        self.name, self.lead, self.back, self.events = name, [], [], []
        self.n = 0

    def gap(self, sec):
        self.lead.append(np.zeros(int(sec * SR), np.float32))
        self.n += int(sec * SR)

    def put(self, take, a, b, kind, text, op="copy", group=None, boundary=("synthesis", "synthesis"), fx=None):
        y = take.x[a:b].copy()
        if fx is not None:
            y = fx(y)
        s = self.n
        self.lead.append(y.astype(np.float32))
        self.n += len(y)
        self.events.append({"lane": "lead", "kind": kind, "text": text, "start": s, "end": self.n,
                            "boundary": {"start": boundary[0], "end": boundary[1]}, "group": group,
                            "source": {"take": take.id, "start": int(a), "end": int(b), "operation": op}})
        return s

    def word(self, take, i, kind="word", **kw):
        a, b = take.word(i)
        return self.put(take, a, b, kind, take.meta["words"][i]["text"], **kw)

    def phrase(self, take, first=0, kind="word"):
        for i in range(first, len(take.meta["words"])):
            self.word(take, i, kind)
            nxt = take.meta["words"][i + 1]["start"] if i + 1 < len(take.meta["words"]) else None
            if nxt is not None:
                a = take.meta["words"][i]["end"]
                if nxt > a:  # keep the take's own inter-word samples so the phrase stays continuous
                    self.lead.append(take.x[a:nxt].copy())
                    self.n += nxt - a

    def finish(self, out, backing=None, bed=False, leak=None):
        lead = np.concatenate(self.lead + [np.zeros(int(0.5 * SR), np.float32)])
        back = np.zeros_like(lead)
        if backing is not None:
            m = min(len(backing), len(back))
            back[:m] += backing[:m]
        if leak is not None:  # leak of the lead into the backing stem: filtered, quieter, slightly late
            d = int(0.004 * SR)
            l = sosfilt(butter(2, 2500, fs=SR, output="sos"), lead) * leak
            back[d:] += l[:-d]
            self.events.append({"lane": "backing", "kind": "leak", "text": "<lead leakage>", "start": d,
                                "end": len(lead), "boundary": {"start": "edit", "end": "edit"}, "group": None,
                                "source": {"take": "lead", "operation": f"lowpass 2.5 kHz x{leak}, +4 ms"}})
        master = lead + back
        if bed:
            master = master + music_bed(len(master))
        d = out / self.name
        d.mkdir(parents=True, exist_ok=True)
        for nm, y in (("lead", lead), ("backing", back), ("master", master)):
            sf.write(str(d / f"{nm}.wav"), y.astype(np.float32), SR, subtype="FLOAT")
        (d / "fixture.json").write_text(json.dumps({"name": self.name, "sampleRate": SR, "samples": len(lead),
                                                    "bed": bed, "events": self.events}, indent=1))


def music_bed(n):
    rng = np.random.default_rng(3)
    y = np.zeros(n, np.float32)
    beat = int(0.5 * SR)
    t = np.arange(int(0.12 * SR)) / SR
    kick = 0.5 * np.sin(2 * np.pi * (50 + 60 * np.exp(-t * 30)) * t) * np.exp(-t * 18)
    hat = rng.standard_normal(int(0.03 * SR)) * np.exp(-np.arange(int(0.03 * SR)) / (0.006 * SR)) * 0.08
    hat = sosfilt(butter(4, 7000, "high", fs=SR, output="sos"), hat)
    for s in range(0, n - len(kick), beat):
        y[s:s + len(kick)] += kick
        h = s + beat // 2
        if h + len(hat) < n:
            y[h:h + len(hat)] += hat
    tt = np.arange(n) / SR
    y += 0.03 * (np.sin(2 * np.pi * 110 * tt) + 0.5 * np.sin(2 * np.pi * 165 * tt))
    return y


def pitch(steps):
    return lambda y: librosa.effects.pitch_shift(y, sr=SR, n_steps=steps)


def stretch(rate):
    return lambda y: librosa.effects.time_stretch(y, rate=rate)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--takes", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    T = {t: Take(args.takes, t) for t in ("phrase-slow", "phrase-mid", "phrase-fast", "clocked", "who",
                                         "second-voice", "fricatives", "phew", "vowel", "invented", "scat", "dutch")}
    mid = T["phrase-mid"]
    take0, take1 = mid.word(0)
    tk = mid.tokens(0)

    b = Builder("f01-stutter-consonant")  # "t t t Take it away from me now"
    b.gap(0.4)
    burst = (take0, take0 + int(0.06 * SR))
    for _ in range(3):
        b.put(mid, *burst, "partial", "t", group="g1", boundary=("synthesis", "edit"))
        b.gap(0.05)
    b.phrase(mid)
    b.finish(args.out, bed=True)

    b = Builder("f02-stutter-syllable")  # "ta ta ta Take ..."
    b.gap(0.4)
    syl = (take0, tk[1]["end"] if len(tk) > 1 else take0 + int(0.12 * SR))
    for _ in range(3):
        b.put(mid, *syl, "repeat", "ta", group="g1", boundary=("synthesis", "synthesis"))
    b.phrase(mid)
    b.finish(args.out, bed=True)

    b = Builder("f03-repeated-word")  # "who who who is knocking at the wall"
    b.gap(0.4)
    for _ in range(3):
        b.word(T["who"], 0, "repeat", group="g1")
        b.gap(0.03)
    b.phrase(T["who"], 1)
    b.finish(args.out, bed=True)

    c = T["clocked"]  # mimic Single File: c c c cl c c Cl- Clo- Clocked
    c0, c1 = c.word(0)
    ctk = c.tokens(0)
    b = Builder("f04-rapid-stutter")
    b.gap(0.4)
    k = (c0, c0 + int(0.035 * SR))
    for frag, txt in ((k, "c"), (k, "c"), (k, "c"), ((c0, ctk[1]["end"]), "cl"), (k, "c"), (k, "c"),
                      ((c0, ctk[1]["end"]), "Cl-"), ((c0, ctk[2]["end"]), "Clo-")):
        b.put(c, *frag, "repeat", txt, group="g1", boundary=("synthesis", "edit"))
        b.gap(0.025)
    b.phrase(c)
    b.finish(args.out, bed=True)

    a0, a1 = mid.word(2)  # "away"
    b = Builder("f05-digital-retrigger")
    b.gap(0.4)
    for _ in range(5):
        b.put(mid, a0, a0 + int(0.08 * SR), "repeat", "a-", group="g1", boundary=("edit", "edit"))
    b.phrase(mid, 2)
    b.finish(args.out, bed=True)

    b = Builder("f06-pitched-repeats")
    b.gap(0.4)
    for st in (0, 3, -3):
        b.put(mid, a0, a1, "repeat", "away", op=f"pitch {st:+d} st", group="g1", fx=pitch(st) if st else None)
        b.gap(0.05)
    b.finish(args.out, bed=True)

    b = Builder("f07-partial-word")  # "Take it awa-  Take it away from me now"
    b.gap(0.4)
    b.word(mid, 0); b.word(mid, 1)
    b.put(mid, a0, a0 + (a1 - a0) // 2, "partial", "awa-", boundary=("synthesis", "edit"))
    b.gap(0.35)
    b.phrase(mid)
    b.finish(args.out, bed=True)

    b = Builder("f08-sustained")
    b.gap(0.4)
    b.put(T["vowel"], 0, len(T["vowel"].x), "vocalise", "ahhh", op="copy")
    b.gap(0.3)
    b.put(T["vowel"], 0, len(T["vowel"].x), "vocalise", "ahhhhhh", op="stretch x0.4", fx=stretch(0.4))
    b.gap(0.3)
    for i, w in enumerate(T["fricatives"].meta["words"]):
        b.word(T["fricatives"], i, "unvoiced")
        b.gap(0.25)
    b.put(T["phew"], 0, len(T["phew"].x), "vocalise", "phew")
    b.finish(args.out, bed=True)

    b = Builder("f09-echo-reverb")
    b.gap(0.4)
    b.phrase(mid)
    lead = np.concatenate(b.lead + [np.zeros(int(1.0 * SR), np.float32)])
    d = int(0.25 * SR)
    echo = np.zeros_like(lead); echo[d:] = 0.35 * lead[:-d]
    ir = np.random.default_rng(5).standard_normal(int(0.8 * SR)) * np.exp(-np.arange(int(0.8 * SR)) / (0.18 * SR)) * 0.02
    verb = np.convolve(lead, ir)[:len(lead)]
    b.lead = [lead + echo + verb]
    b.n = len(lead)
    for e in list(b.events):
        b.events.append(dict(e, kind="echo", start=e["start"] + d, end=e["end"] + d, boundary={"start": "edit", "end": "edit"},
                             source=dict(e["source"], operation="echo +250 ms x0.35")))
    b.finish(args.out, bed=True)

    b = Builder("f10-distortion")
    b.gap(0.4)
    b.phrase(mid)
    y = np.concatenate(b.lead)
    b.lead = [np.tanh(6 * y / (np.abs(y).max() + 1e-9)) * 0.5]
    b.finish(args.out, bed=True)

    for tid in ("phrase-slow", "phrase-mid", "phrase-fast"):
        b = Builder(f"f11-speed-{tid.split('-')[1]}")
        b.gap(0.4)
        b.phrase(T[tid])
        b.finish(args.out, bed=True)

    b = Builder("f12-leakage")
    b.gap(0.4)
    b.phrase(mid)
    b.finish(args.out, leak=0.25, bed=True)

    b = Builder("f13-independent-voices")
    b.gap(0.4)
    b.phrase(mid)
    sv = T["second-voice"]
    bk = np.zeros(int(0.4 * SR) + int(0.6 * SR) + len(sv.x), np.float32)
    off = int(1.0 * SR)
    bk[off:off + len(sv.x)] = 0.8 * librosa.effects.pitch_shift(sv.x, sr=SR, n_steps=-4)
    for i, w in enumerate(sv.meta["words"]):
        b.events.append({"lane": "backing", "kind": "word", "text": w["text"], "start": off + w["start"],
                         "end": off + w["end"], "boundary": {"start": "synthesis", "end": "synthesis"}, "group": None,
                         "source": {"take": sv.id, "start": w["start"], "end": w["end"], "operation": "pitch -4 st x0.8"}})
    b.finish(args.out, backing=bk, bed=True)

    for tid, kind in (("invented", "word"), ("scat", "word"), ("dutch", "word")):
        b = Builder(f"f14-{tid}")
        b.gap(0.4)
        b.phrase(T[tid], 0, kind)
        b.finish(args.out, bed=True)
    print("fixtures written")


if __name__ == "__main__":
    main()
