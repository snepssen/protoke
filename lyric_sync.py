"""Persistent, bounded manual timing edits for a corrected transcript."""

from __future__ import annotations

import hashlib
import json
import math
import os
from pathlib import Path
import tempfile


MIN_WORD_SECONDS = 0.06


def write_json(path, data):
    write_text(path, json.dumps(data, ensure_ascii=False))


def write_text(path, text):
    """Replace a sidecar only after its complete new contents have been written."""
    path = Path(path)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", delete=False,
                                     dir=path.parent, suffix=".tmp") as handle:
        temp = handle.name
        try:
            handle.write(text)
            handle.close()
            os.replace(temp, path)
        finally:
            if os.path.exists(temp):
                os.unlink(temp)


class Draft:
    def __init__(self, path, lines, duration):
        self.path = Path(path)
        self.lines = lines
        self.words = [word for line in lines for word in line]
        self.duration = duration
        self.editable = [index for index, word in enumerate(self.words)
                         if not word.get("timing_reliable", True)]
        self.source = hashlib.sha256(json.dumps(lines, sort_keys=True).encode()).hexdigest()
        self.edits = self.read_edits()

    def read_edits(self):
        try:
            saved = json.loads(self.path.read_text(encoding="utf-8"))
            if saved["source"] != self.source or not isinstance(saved["edits"], dict):
                return {}
        except (OSError, ValueError, TypeError, KeyError):
            return {}
        edits = {}
        for index in range(len(self.words)):
            key = str(index)
            if key not in saved["edits"]:
                continue
            times = saved["edits"][key]
            if times is None or (
                    isinstance(times, list) and len(times) == 2
                    and all(type(time) in (int, float) and math.isfinite(time) for time in times)
                    and 0 <= times[0] <= times[1] <= self.duration
                    and times[1] - times[0] + 1e-8 >= MIN_WORD_SECONDS):
                edits[key] = times
        while True:
            invalid = []
            for key, times in edits.items():
                if times is not None:
                    low, high = self.bounds(int(key), edits)
                    if times[0] < low or times[1] > high:
                        invalid.append(key)
            if not invalid:
                return edits
            for key in invalid:
                del edits[key]

    def pending(self):
        return next((index for index in self.editable if str(index) not in self.edits), None)

    def anchor(self, index, stride, edits):
        stop = len(self.words) if stride > 0 else -1
        for offset in range(index + stride, stop, stride):
            key = str(offset)
            if key in edits:
                if edits[key] is not None:
                    return offset, edits[key]
            else:
                word = self.words[offset]
                if word.get("timing_reliable", True):
                    return offset, (word["start"], word["end"])
        return None, (self.duration, 0.0)

    def bounds(self, index, edits=None):
        edits = self.edits if edits is None else edits
        before, (_, start) = self.anchor(index, -1, edits)
        _, (end, _) = self.anchor(index, 1, edits)
        # A recognised word may begin before the previous one has ended.
        word = self.words[index]
        if word.get("timing_reliable", True) and before is not None and str(before) not in edits:
            start = min(start, word["start"])
        return start, min(end, self.duration)

    def check_index(self, index, revisit):
        if type(index) is not int or not 0 <= index < len(self.words):
            raise ValueError("Choose a word from this song.")
        if not revisit and index != self.pending():
            raise ValueError("This word is already reviewed. Reload the track to continue.")

    def validate(self, index, start, end, revisit=False):
        self.check_index(index, revisit)
        if isinstance(start, bool) or isinstance(end, bool) or not (
                isinstance(start, (int, float)) and isinstance(end, (int, float))
                and math.isfinite(start) and math.isfinite(end)):
            raise ValueError("Enter valid start and end times.")
        low, high = self.bounds(index)
        if start < low or end > high or end - start + 1e-8 < MIN_WORD_SECONDS:
            raise ValueError("Keep the word inside the available gap, at least 60 ms long.")
        return [start, end]

    def save(self, index, times, revisit=False):
        existing = self.read_edits()
        if existing != self.edits:
            self.edits = existing
            raise ValueError("Timing was saved in another editor. Reload the track to continue.")
        self.check_index(index, revisit)
        if times is not None:
            times = self.validate(index, *times, revisit=revisit)
        edits = {**self.edits, str(index): times}
        write_json(self.path, {"source": self.source, "edits": edits})
        self.edits = edits

    def resolved(self, tentative=None, revisit=False):
        """Keep anchors fixed and redistribute display-only words around edits."""
        edits = dict(self.edits)
        if tentative is not None:
            index, start, end = tentative
            edits[str(index)] = self.validate(index, start, end, revisit=revisit)
        words = [dict(word) for word in self.words]
        for key, times in edits.items():
            if times is None:
                words[int(key)]["timing_reliable"] = False
                words[int(key)]["manualUntimed"] = True
            else:
                words[int(key)].update(start=times[0], end=times[1],
                                       timing_reliable=True, manual=True)
        index = 0
        while index < len(words):
            if words[index].get("timing_reliable", True):
                index += 1
                continue
            stop = index + 1
            while stop < len(words) and not words[stop].get("timing_reliable", True):
                stop += 1
            start = words[index - 1]["end"] if index else words[index]["start"]
            end = words[stop]["start"] if stop < len(words) else words[stop - 1]["end"]
            start, end = min(start, self.duration), min(max(start, end), self.duration)
            step = (end - start) / (stop - index)
            for offset in range(index, stop):
                words[offset].update(start=start + (offset - index) * step,
                                     end=end if offset + 1 == stop else start + (offset - index + 1) * step)
            index = stop
        lines = []
        offset = 0
        for line in self.lines:
            lines.append(words[offset:offset + len(line)])
            offset += len(line)
        return words, lines

    def focus(self, index=None):
        if index is None:
            index = self.pending()
        if index is None:
            return None
        self.check_index(index, revisit=True)
        low, high = self.bounds(index)
        left, _ = self.anchor(index, -1, self.edits)
        right, _ = self.anchor(index, 1, self.edits)
        words, _ = self.resolved()
        word = words[index]
        # Propose what is shown: an overlapping word is highlighted until the next begins.
        start, end = max(word["start"], low), min(word["end"], high)
        if end <= start:
            start, end = word["start"], word["end"]
        return {"index": index, "text": word["text"], "low": low, "high": high,
                "start": start, "end": end, "leftAnchor": left, "rightAnchor": right,
                "previous": words[index - 1]["text"] if index else "",
                "next": words[index + 1]["text"] if index + 1 < len(words) else ""}
