"""Which code did each part of the work, counted as it happens.

Native tools and their Python references give the same results, so only a
record like this shows which of the two ran. Support and Settings read it at
`GET /api/implementations`; a fallback to Python is never reported as native.
"""

import threading

NATIVE, PYTHON, FFMPEG = "native", "python", "ffmpeg"

_LOCK = threading.Lock()
_COUNTS = {}
_LISTENER = None


def used(part, who):
    with _LOCK:
        counts = _COUNTS.setdefault(part, {})
        counts[who] = counts.get(who, 0) + 1
    if _LISTENER:
        _LISTENER(part, who)


def choose(part, answer):
    """`answer` of a native tool, noting whether Python has to do it instead."""
    used(part, NATIVE if answer else PYTHON)
    return answer


def listen(listener):
    """For the preparation worker: tell the service, which keeps the counts."""
    global _LISTENER
    _LISTENER = listener


def counted():
    with _LOCK:
        return {part: dict(counts) for part, counts in _COUNTS.items()}
