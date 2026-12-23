"""A prepared song as a document: everything preparation found, without the program that found it.

``Song.json`` holds named sections and ``Arrays.bin`` the long number lists, bit for bit. The
format, its owners and its rules are in docs/prepared-song.md. ``macos/Sources/ProtokeStudio``
reads and writes the same files.

What other files own is not repeated here: hand timing (``.sync.json`` and its relatives), display
choices (``.karaoke.json``) and a project's settings (its manifest). The document keeps the
baselines those apply to. Nothing in it is executed, and no pickle is ever read.
"""
from __future__ import annotations

from array import array
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import sys

import audio_visuals
import lyric_sync
import party_motion
import performance_evidence

SCHEMA = "protoke.prepared-song/1"
DOCUMENT, ARRAYS, OWNERSHIP = "Song.json", "Arrays.bin", "native-ownership.json"
#: The document's folder in a project, and its asset name in the manifest.
FOLDER, ASSET = "Prepared", "prepared"
MAX_DOCUMENT, MAX_ARRAYS = 64 * 1024 * 1024, 1024 * 1024 * 1024
#: The saved performance's lines, when they are those of the performance timeline.
SAME = {"$same": "performance"}
#: Shorter lists stay readable in the JSON.
INLINE = 48
TYPES = {"f8": ("d", 8), "f4": ("f", 4), "i4": ("i", 4)}

SONG = {"name": "name", "duration": "duration", "colour_seed": "colourSeed", "reference": "lyricSource"}
MEDIA = {"audio": "master", "cover": "cover", "lyrics": "lyrics", "mix": "mix", "artwork": "preparedArtwork",
         "vocalPreview": "voicePreview", "transcript": "transcript", "rawTranscript": "recognised", "acoustic": "acousticReport",
         "out_dir": "outputFolder", "out_path": "output"}
DRAFTS = {"draft": "written", "performanceDraft": "performance", "observationDraft": "observation"}
#: Fields of the running studio that are made again when needed.
TRANSIENT = {"folder", "clip"}


class Unsupported(ValueError):
    """Not a prepared song this version can read."""


# ---------------------------------------------------------------- numbers

class _Writer:
    def __init__(self, reference):
        self.data = bytearray()
        self.reference = reference

    def _store(self, kind, values, shape, single=False):
        code, size = TYPES[kind]
        self.data += b"\0" * (-len(self.data) % 8)
        row = {"$array": len(self.data), "type": kind, "shape": shape}
        packed = array(code, values)
        if sys.byteorder == "big":
            packed.byteswap()
        self.data += packed.tobytes()
        return row

    def value(self, item):
        if item is None or isinstance(item, (str, bool)):
            return item
        if type(item) is int:
            return item
        if isinstance(item, float):
            return float(item)
        if isinstance(item, Path):
            return self.reference(item)
        if isinstance(item, dict):
            if any(not isinstance(key, str) for key in item):
                raise TypeError("A prepared song cannot hold a table without names.")
            return {key: self.value(entry) for key, entry in item.items()}
        if isinstance(item, (list, tuple)):
            return self._numbers(item) or [self.value(entry) for entry in item]
        if hasattr(item, "dtype") and item.dtype.str in ("<f4", "<f8"):
            row = self._store("f4" if item.dtype.str == "<f4" else "f8", item.ravel(), list(item.shape))
            row["measured"] = True
            return row
        raise TypeError(f"A prepared song cannot hold {type(item).__name__}.")

    def _numbers(self, item):
        """The list in the array file, when it is long and holds one kind of number."""
        nested = bool(item) and isinstance(item[0], (list, tuple))
        width = len(item[0]) if nested else 1
        if len(item) * width < INLINE or nested and any(
                not isinstance(row, (list, tuple)) or len(row) != width for row in item):
            return None
        flat = [value for row in item for value in row] if nested else item
        shape = [len(item), width] if nested else [len(item)]
        kinds = set(map(type, flat))
        if kinds == {float}:
            return self._store("f8", flat, shape)
        if kinds == {int} and all(-2**31 <= value < 2**31 for value in flat):
            return self._store("i4", flat, shape)
        return None


class _Reader:
    def __init__(self, data, resolve):
        self.data = data
        self.resolve = resolve

    def value(self, item):
        if isinstance(item, list):
            return [self.value(entry) for entry in item]
        if not isinstance(item, dict):
            return item
        if "$array" in item:
            return self._numbers(item)
        if any(key in item for key in ("$path", "$file", "$asset")):
            return self.resolve(item)
        return {key: self.value(entry) for key, entry in item.items()}

    def _numbers(self, row):
        try:
            code, size = TYPES[row["type"]]
            start, shape = row["$array"], row["shape"]
            if type(start) is not int or len(shape) not in (1, 2) or any(type(n) is not int or n < 0 for n in shape):
                raise ValueError
            count = math.prod(shape)
            if start < 0 or start + count * size > len(self.data):
                raise ValueError
        except (KeyError, TypeError, ValueError):
            raise Unsupported("The prepared song's measurements are damaged.") from None
        packed = array(code)
        packed.frombytes(self.data[start:start + count * size])
        if sys.byteorder == "big":
            packed.byteswap()
        if row.get("measured"):
            import numpy as np
            return np.frombuffer(packed.tobytes(), dtype="=f4" if code == "f" else "=f8").reshape(shape).copy()
        values = packed.tolist()
        return values if len(shape) == 1 else [values[i:i + shape[1]] for i in range(0, count, shape[1] or 1)]


# ---------------------------------------------------------------- the document

def _draft(draft):
    return draft and {"edits": Path(draft.path), "lines": draft.lines, "duration": draft.duration}


def _analysis(analysis):
    if analysis is None:
        return None
    plan = analysis.motion
    return {"duration": analysis.duration, "waveform": analysis.waveform, "bands": analysis.bands,
            "strength": analysis.strength, "beats": analysis.beats, "beatOffset": analysis.beat_offset,
            "origin": analysis.origin, "vocals": analysis.vocals,
            "motion": plan and {"beats": plan.beats, "vhs": plan.vhs, "order": plan.order,
                                "vhsFallback": plan.vhs_fallback, "maxGap": plan.max_gap}}


def _evidence(evidence):
    if evidence is None:
        return None
    kept = {key: value for key, value in evidence.items() if key not in ("cache", "stats")}
    kept["sources"] = [{**source, "path": Path(source["path"])} for source in evidence["sources"].values()]
    return kept


def _artwork(cached):
    """The artwork analysis in use, with its derived pictures as files."""
    if not cached:
        return None

    def files(item):
        if isinstance(item, dict):
            return {key: files(entry) for key, entry in item.items()}
        if isinstance(item, (list, tuple)):
            return [files(entry) for entry in item]
        return Path(item) if isinstance(item, str) and os.path.isabs(item) and os.path.isfile(item) else item
    return {"identity": cached[0][1], "analysis": files(cached[1])}


def _sections(prepared):
    path = lambda value: Path(value) if value else None  # noqa: E731
    shared = prepared.get("shared")
    known = {*SONG, *MEDIA, *DRAFTS, *TRANSIENT, "companions", "defaultCover", "settings", "timingSource", "generatedTimeline",
             "performance", "acousticPilot", "pilotProjection", "evidence", "structure", "shared", "vocalWave", "analysis",
             "stages", "_projectStems", "_projectDirection", "_directionSnapshot", "_directorArtwork"}
    unknown = [key for key in prepared if key not in known and not key.startswith("_")]
    if unknown:
        raise TypeError("A prepared song has no place for " + ", ".join(sorted(unknown)) + ".")
    ownership = Path(prepared["folder"]) / OWNERSHIP if prepared.get("folder") else None
    drafts = {name: _draft(prepared.get(key)) for key, name in DRAFTS.items()}
    if prepared.get("timingSource"):
        drafts["written"] = None            # the timeline in use is one of the other two
    artwork = prepared.get("_directorArtwork")          # of a picture that may have been replaced since
    performance = prepared.get("performance")
    if performance and drafts["performance"] and performance.get("lines") is prepared["performanceDraft"].lines:
        performance = {**performance, "lines": SAME}     # keeps its place among the fields
    if performance and performance.get("report"):
        performance = {**performance, "report": Path(performance["report"])}
    return {
        "song": {name: prepared.get(key) for key, name in SONG.items()},
        "media": {**{name: path(prepared.get(key)) for key, name in MEDIA.items()},
                  "neutralCover": bool(prepared.get("defaultCover")),
                  "companions": {key: path(value) if isinstance(value, str) else value
                                 for key, value in prepared["companions"].items()}},
        "settings": prepared["settings"],
        "analysis": {key: prepared["settings"].get(key) for key in ("lyricFree", "stemMode", "acousticQuality")},
        "timing": {**drafts, "source": prepared.get("timingSource"), "generated": prepared.get("generatedTimeline"),
                   "saved": performance},
        "acoustic": {"pilot": prepared.get("acousticPilot"), "projection": prepared.get("pilotProjection"),
                     "ownership": ownership if ownership and ownership.is_file() else None,
                     "shared": shared and {"timeline": shared.timeline, "sources": shared.sources,
                                           "grouped": shared.structure is not None, "includeGaps": shared.include_gaps}},
        "music": {"evidence": _evidence(prepared.get("evidence")), "structure": prepared.get("structure"),
                  "analysis": _analysis(prepared.get("analysis")), "voiceWave": prepared.get("vocalWave"),
                  "stems": prepared.get("_projectStems") and [{**row, "path": Path(row["path"])} for row in prepared["_projectStems"]]},
        "direction": {"snapshot": prepared.get("_directionSnapshot"), "saved": path(prepared.get("_projectDirection")),
                      "artwork": _artwork(artwork if artwork and artwork[0][0] == prepared.get("cover") else None)},
        "stages": prepared.get("stages"),
    }


def write(prepared, folder):
    """Write the document for `prepared` into its own `folder` and return its path.

    The document appears last, so an interrupted write leaves the earlier one or none.
    """
    folder = Path(folder).resolve()

    def reference(path):
        real = Path(os.path.realpath(path))
        return {"$file": real.relative_to(folder).as_posix()} if real.is_relative_to(folder) else {"$path": str(path)}

    writer = _Writer(reference)
    document = {"schema": SCHEMA, **{key: writer.value(value) for key, value in _sections(prepared).items()}}
    arrays = bytes(writer.data)
    # A new name each time: the earlier document stays whole until this one replaces it.
    name, earlier = ARRAYS, None
    if (folder / DOCUMENT).exists():
        earlier = json.loads((folder / DOCUMENT).read_bytes())["arrays"]
        name = hashlib.sha256(arrays).hexdigest()[:16] + "-" + ARRAYS
    (folder / name).write_bytes(arrays)
    document["arrays"] = name
    document["files"] = {name: {"sha256": hashlib.sha256(arrays).hexdigest(), "bytes": len(arrays)}}
    path = folder / DOCUMENT
    lyric_sync.write_json(path, document)
    if earlier and earlier != name:
        (folder / earlier).unlink(missing_ok=True)
    return path


#: What a project owns elsewhere, or what is made again from its files.
_NOT_IN_PROJECTS = {"mix", "preparedArtwork", "voicePreview", "acousticReport", "outputFolder", "output"}


def embed(path, folder, assets):
    """Write a prepared song's document as part of a project, into the new `folder`.

    `assets` maps the real path of each of the project's files to its name in the manifest. The
    document names those, brings along the other files it needs and holds no other path.
    `ProjectWriter.swift` does the same, byte for byte.
    """
    source, folder = Path(path).resolve().parent, Path(folder)
    document = json.loads(Path(path).read_bytes())
    folder.mkdir()
    files = {}

    def add(origin, name):
        shutil.copyfile(origin, folder / name)
        files[name] = {"sha256": hashlib.sha256((folder / name).read_bytes()).hexdigest(), "bytes": (folder / name).stat().st_size}

    copied = {}

    def value(item):
        if isinstance(item, list):
            return [value(entry) for entry in item]
        if not isinstance(item, dict):
            return item
        if "$path" not in item and "$file" not in item:
            return {key: value(entry) for key, entry in item.items()}
        real = os.path.realpath(item["$path"] if "$path" in item else source / item["$file"])
        if real in assets:
            return {"$asset": assets[real]}
        if not os.path.isfile(real):
            return None
        if real not in copied:
            name = os.path.basename(real)
            while name in files or name == DOCUMENT:
                name = "_" + name
            add(real, name)
            copied[real] = name
        return {"$file": copied[real]}

    add(source / document["arrays"], ARRAYS)
    timing, media = document["timing"], document["media"]
    drafts = [timing[name] for name in DRAFTS.values() if timing[name]]
    master = Path((media["master"].get("$path") or media["master"].get("$file"))).stem
    media = {key: None if key in _NOT_IN_PROJECTS or key == "transcript" and drafts or key == "cover" and media["neutralCover"]
             else entry for key, entry in media.items()}
    timing = {key: {**entry, "edits": _suffix(entry["edits"], master)} if key in DRAFTS.values() and entry else
              {**entry, "report": None} if key == "saved" and entry and "report" in entry else entry
              for key, entry in timing.items()}
    result = {}
    for key, entry in document.items():
        if key == "files":
            continue
        entry = {"media": media, "timing": timing, "settings": None}.get(key, entry)
        if key == "direction":
            entry = {**entry, "saved": None}
        result[key] = ARRAYS if key == "arrays" else value(entry)
    lyric_sync.write_json(folder / DOCUMENT, {**result, "files": files})
    return folder / DOCUMENT


def _suffix(edits, master):
    """The part of a hand-timing file's name after the song's: it lies beside the song."""
    name = Path(edits.get("$path") or edits["$file"]).name
    if not name.startswith(master):
        raise ValueError("The song's hand timing has another name than the song.")
    return name[len(master):]


def read(path, assets=None, *, settings=None, song=None, checksum=None):
    """The `prepared` dictionary of a document.

    For a document in a project, `assets` maps its asset names to paths, `settings` are the
    project's and `song` is its audio, beside which the hand timing is.
    """
    path = Path(path).resolve()
    folder = path.parent
    if not path.is_file():
        raise Unsupported("A file of the prepared song is missing or damaged.")
    if path.stat().st_size > MAX_DOCUMENT:
        raise Unsupported("The prepared song is too large.")
    try:
        content = path.read_bytes()
        if checksum and hashlib.sha256(content).hexdigest() != checksum:
            raise Unsupported("A file of the prepared song is missing or damaged.")
        document = json.loads(content)
    except ValueError as error:
        raise error if isinstance(error, Unsupported) else Unsupported("The prepared song is not valid JSON.") from None
    if not isinstance(document, dict) or document.get("schema") != SCHEMA:
        raise Unsupported("This prepared song was written by another version of Protoke.")
    try:
        data = b""
        for name, row in document["files"].items():
            file = folder / name
            if Path(name).name != name or not file.is_file() or file.stat().st_size != row["bytes"] or row["bytes"] > MAX_ARRAYS:
                raise Unsupported("A file of the prepared song is missing or damaged.")
            content = file.read_bytes()
            if hashlib.sha256(content).hexdigest() != row["sha256"]:
                raise Unsupported("A file of the prepared song is missing or damaged.")
            if name == document["arrays"]:
                data = content

        def resolve(row):
            if "$asset" in row:
                if row["$asset"] not in (assets or {}):
                    raise Unsupported("The prepared song names a file that its project does not have.")
                return str(assets[row["$asset"]])
            if "$file" in row:
                target = Path(os.path.normpath(folder / row["$file"]))
                if not target.is_relative_to(folder):
                    raise Unsupported("The prepared song points outside its folder.")
                return str(target)
            if assets is not None:
                raise Unsupported("The prepared song points outside its project.")
            return row["$path"]
        return _prepared({key: _Reader(data, resolve).value(value) for key, value in document.items() if key not in ("files", "arrays")},
                         folder, settings, song)
    except (KeyError, TypeError, AttributeError, IndexError):
        raise Unsupported("The prepared song is incomplete.") from None


def _prepared(document, folder, settings, song):
    media, timing, acoustic, music = (document[key] for key in ("media", "timing", "acoustic", "music"))
    result = {key: document["song"][name] for key, name in SONG.items()}
    result.update({key: media[name] for key, name in MEDIA.items()})
    result.update(folder=str(folder), defaultCover=media["neutralCover"], companions=media["companions"],
                  settings=settings if settings is not None else document["settings"], draft=None)
    for key, name in DRAFTS.items():
        row = timing[name]
        if row:
            edits = row["edits"]
            file = edits if song is None else os.path.splitext(song)[0] + edits
            result[key] = lyric_sync.Draft(file, row["lines"], row["duration"])
    saved = timing["saved"]
    if saved is not None:
        if saved.get("lines") == SAME:
            saved["lines"] = result["performanceDraft"].lines
        result["performance"] = saved
    if timing["source"]:
        result["draft"] = result["observationDraft" if timing["source"] == "observation" else "performanceDraft"]
        result.update(timingSource=timing["source"], generatedTimeline=timing["generated"])
    evidence = music["evidence"]
    if evidence:
        sources = {row["id"]: row for row in evidence.pop("sources")}
        warnings = {"warnings": evidence.pop("warnings")} if "warnings" in evidence else {}
        evidence = {**evidence, "sources": sources, "stats": [], "cache": cache(), **warnings}
    result["evidence"] = evidence
    if music["structure"] is not None:
        result["structure"] = music["structure"]
    if shared := acoustic["shared"]:
        result["shared"] = performance_evidence.Evidence(
            shared["timeline"], shared["sources"], result.get("structure") if shared["grouped"] else None, shared["includeGaps"])
    if music["analysis"]:
        result["analysis"] = _restored(music["analysis"])
    for key, value in (("vocalWave", music["voiceWave"]), ("acousticPilot", acoustic["pilot"]),
                       ("pilotProjection", acoustic["projection"]), ("stages", document["stages"]),
                       ("_projectStems", music["stems"]), ("_projectDirection", document["direction"]["saved"]),
                       ("_directionSnapshot", document["direction"]["snapshot"])):
        if value is not None:
            result[key] = value
    if art := document["direction"]["artwork"]:
        result["_directorArtwork"] = ((result["cover"], art["identity"]), art["analysis"])
    if settings is not None:
        result["_preparedWith"] = document["analysis"]
    if result["vocalPreview"] is None:
        del result["vocalPreview"]
    return result


def _restored(row):
    plan = row["motion"]
    return audio_visuals.Analysis(
        row["duration"], row["waveform"], row["bands"], [tuple(point) for point in row["strength"]], row["beats"], row["beatOffset"],
        plan and party_motion.Plan(tuple(plan["beats"]), plan["vhs"], tuple(plan["order"]), plan["vhsFallback"], plan["maxGap"]),
        row["origin"], row["vocals"])


def cache():
    import platform_support
    return os.path.join(platform_support.cache_dir(), "musical")
