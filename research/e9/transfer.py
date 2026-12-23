"""Secondary, domain-trained WSOLA teacher and original-speed distillation control."""

import time, resource
import numpy as np
from features import CFG, dump, measure, peaks
from model import fit, HEADS
from samples import clips
from scoring import evaluate, metrics, tune
from views import observations


def main():
    start = time.monotonic()

    def build(split):
        return [(c, *measure(c.x, c.sr)) for c in clips(split)]

    def expanded(rows):
        result = []
        for c, *_ in rows:
            t, x, s, m, meta = observations(c, "wsola", 2, "filter")
            # fit() uses sample coordinates to project labels. View grid is regular only
            # in output samples, and the WSOLA weighted centre may backtrack.
            result.append((c, m, x, s))
        return result

    def blank(rows):
        return [np.ones((len(t), len(HEADS)), dtype="f") for c, t, x, s in rows]

    train = build("train")
    dev = build("dev")
    big = expanded(train)
    # Use original development to set the threshold for transfer back to original speed.
    teacher = fit(big, dev, blank(big), "teacher")
    det = tune([(c, t, s) for c, t, x, s in dev], np.arange(0.75, 13, 0.5))

    def positions(c, m, p, h):
        ids = peaks(p[:, :2], h, round(c.sr * CFG["hopMs"] / 1000) / c.sr)
        return [m[i[(m[i] > 0.025 * c.sr) & (m[i] < len(c.x) - 0.025 * c.sr)]] for i in ids]

    def view_eval(rows):
        out = {}
        for c, m, x, s in expanded(rows):
            out.setdefault(c.group, []).append((c, positions(c, m, teacher(x), teacher.h)))
        return {k: metrics(v) for k, v in out.items()}

    w = blank(train)
    audit = {}
    for i, ((c, t, x, s), (_, m, z, _)) in enumerate(zip(train, big)):
        estimated = positions(c, m, teacher(z), teacher.h)
        observed = positions(c, t, s, det)
        tol = c.sr * (0.01 if c.group == "digital" else 0.03)
        transferred = []
        for k, r in enumerate(c.edges()):
            for p in r:
                if not len(estimated[k]) or not len(observed[k]):
                    continue
                q = estimated[k][np.argmin(abs(estimated[k] - p))]
                if abs(q - p) <= tol and min(abs(observed[k] - q)) <= tol:
                    transferred.append([k, int(p), int(q)])
                    # Increase trust near the validated location. Keep original training labels.
                    w[i][abs(t - q) < tol, k] = 1.75
        audit[c.name] = transferred
    student = fit(train, dev, w, "distilled")
    test = build("test")
    result = dict(
        transferred=audit,
        teacherThreshold=teacher.h,
        studentThreshold=student.h,
        teacher=view_eval(test),
        student=evaluate([(c, t, student(x)[:, :2]) for c, t, x, s in test], student.h),
    )
    result.update(
        seconds=time.monotonic() - start, rss=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    )
    dump("transfer.json", result)


if __name__ == "__main__":
    main()
