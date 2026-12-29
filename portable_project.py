"""A private project manifest around existing audio and lyric sidecars."""
from __future__ import annotations

import argparse
import errno
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import tempfile

import implementations
import lyric_sync
import native_project
import prepared_song
import stem_evidence
import track_assets

MANIFEST = "Protoke.project.json"
VERSION = 1
SIDECARS = (".words.json", ".json", ".written-lyrics.json", ".corrected.json", ".sync.json",
            ".phonetics.json", ".karaoke.json", ".performance.json", ".performance.sync.json",
            ".observation.sync.json", ".visual.json", ".scene.json")
CHECKSUM = re.compile(r"[0-9a-f]{64}")
SETTING_EXCLUSIONS = {"outputDir", "lyricsFile", "mwCmd", "cover"}


def read(path):
    path = Path(path)
    if path.stat().st_size > 4 * 1024 * 1024:
        raise ValueError("The project manifest is too large.")
    data = json.loads(path.read_bytes())
    if (not isinstance(data, dict) or data.get("format") != "protoke-project"
            or data.get("version") != VERSION or data.get("mode") not in {"portable", "referenced"}
            or not isinstance(data.get("settings"), dict) or not isinstance(data.get("assets"), dict)
            or not 1 <= len(data["assets"]) <= 64 or "master" not in data["assets"]):
        raise ValueError("This project manifest has an unsupported schema.")
    stems = data.get("stems", [])
    if not isinstance(stems, list) or len(stems) > 32 or any(not isinstance(row, dict)
            or not isinstance(row.get("asset"), str) or row["asset"] not in data["assets"]
            or not CHECKSUM.fullmatch(str(row.get("sha256"))) for row in stems):
        raise ValueError("The project contains an invalid stem inventory.")
    for asset, row in data["assets"].items():
        if (not isinstance(row, dict) or not isinstance(row.get("path"), str)
                or not CHECKSUM.fullmatch(str(row.get("sha256")))
                or not isinstance(row.get("external"), bool)
                or asset == "master" and Path(row["path"]).suffix.casefold() not in track_assets.AUDIO_EXTS):
            raise ValueError("The project contains an invalid asset reference.")
        location(path, row, data["mode"])
    return data


def location(manifest, record, mode):
    path = record["path"]
    if record["external"]:
        if mode != "referenced":
            raise ValueError("Portable project assets must be inside the project folder.")
        return Path(path)
    parts = PurePosixPath(path).parts
    root = Path(manifest).resolve().parent
    if not parts or PurePosixPath(path).is_absolute() or any(
            part in {"..", "."} or ":" in part or "\\" in part or "\x00" in part for part in parts):
        raise ValueError("The project contains an unsafe relative asset reference.")
    result = root.joinpath(*parts).resolve()
    if not result.is_relative_to(root):
        raise ValueError("A project asset points outside its folder.")
    return result


def inspect(path, *, verify=False):
    data = read(path)
    issues = []
    for key, row in data["assets"].items():
        target = location(path, row, data["mode"])
        if not target.is_file():
            issues.append({"asset": key, "status": "missing"})
        elif (verify or key in ("master","direction")) and not row.get("editable") and stem_evidence.identity(target) != row["sha256"]:
            issues.append({"asset": key, "status": "different-content"})
    return data, issues


def open_track(path):
    data, issues = inspect(path)
    required = [issue["asset"] for issue in issues if issue["asset"] not in ("analysis", prepared_song.ASSET)]
    if required:
        raise ValueError("Relink these project assets before opening: " + ", ".join(required))
    assets = data["assets"]
    values = {key: str(location(path, assets[key], data["mode"]))
              for key in ("master", "cover", "lyrics", "vocals", "direction") if key in assets}
    settings = {key: value for key, value in data["settings"].items() if key not in SETTING_EXCLUSIONS}
    stems = []
    for stem in data.get("stems", []):
        key = stem.get("asset")
        if key not in assets:
            raise ValueError("A declared project stem has no matching asset.")
        stems.append({**stem, "path": str(location(path, assets[key], data["mode"]))})
    return values, settings, stems


def prepared(manifest):
    """Where a project keeps its prepared song and the files that names, or None."""
    data = read(manifest)
    row = data["assets"].get(prepared_song.ASSET)
    if row is None:
        return None
    paths = {key: str(location(manifest, entry, data["mode"])) for key, entry in data["assets"].items()}
    return {"document": paths[prepared_song.ASSET], "sha256": row["sha256"], "assets": paths}


def relink(manifest, asset, replacement):
    manifest = Path(manifest)
    replacement = Path(replacement).resolve(strict=True)
    data = read(manifest)
    if asset not in data["assets"]:
        raise ValueError("The project has no such asset.")
    row = data["assets"][asset]
    if stem_evidence.identity(replacement) != row["sha256"]:
        raise ValueError("The replacement is different from the project's original asset.")
    if data["mode"] == "referenced":
        if asset == "master":
            sources = []
            for suffix in SIDECARS:
                entry = data["assets"].get("timing" + suffix)
                if entry is None:
                    continue
                source = location(manifest, entry, data["mode"])
                target = replacement.with_suffix(suffix)
                if source == target or not source.is_file():
                    continue
                if target.exists() and stem_evidence.identity(target) != stem_evidence.identity(source):
                    raise ValueError(f"Existing {suffix} differs from the project. Preserve both before relinking.")
                sources.append((source, target, entry))
            for source, target, entry in sources:
                if not target.exists():
                    publish_copy(source, target)
                entry.update(path=str(target), external=True)
        row.update(path=str(replacement), external=True)
        lyric_sync.write_json(manifest, data)
    else:
        target = location(manifest, row, data["mode"])
        if target.exists():
            if stem_evidence.identity(target) == row["sha256"]:
                return
            raise ValueError("Move the conflicting file aside before relinking.")
        target.parent.mkdir(parents=True, exist_ok=True)
        publish_copy(replacement, target)


def publish_copy(source, target):
    with tempfile.TemporaryDirectory(dir=target.parent) as stage:
        staged = Path(stage) / "media"
        shutil.copyfile(source, staged)
        # Publish only if the expected slot is still empty.
        os.link(staged, target)


def create(destination, prepared, settings, *, packed=True, include_evidence=False, ffprobe=None, document=None):
    """Snapshot live project files in a new folder. The source is read-only.

    `document` is the prepared song's own (prepared_song.py), which lets the project open again
    without another preparation.
    """
    destination = Path(destination).resolve()
    master = Path(prepared["audio"]).resolve(strict=True)
    if destination.exists():
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), str(destination))
    stem_rows = stems_of(prepared, master, ffprobe)
    return implementations.choose("Project saving", native_project.create(
        destination, prepared, settings, stem_rows, packed=packed, include_evidence=include_evidence,
        direction=prepared.get("_directionSnapshot"), document=document)) \
        or create_here(destination, prepared, settings, stem_rows, packed=packed, include_evidence=include_evidence, document=document)


def stems_of(prepared, master, ffprobe=None):
    """The stems to save: those of the analysis, else those beside the song, and the voice."""
    rows = list((prepared.get("evidence") or {}).get("sources", {}).values())
    if not rows and ffprobe:
        rows, _ = stem_evidence.sources(master, "automatic", ffprobe)
    vocal = (prepared.get("companions") or {}).get("vocals")
    if vocal and not any(Path(row["path"]).resolve() == Path(vocal).resolve() for row in rows) \
            and "isolated-vocals" not in {row["id"] for row in rows}:
        rows.append({"id": "isolated-vocals", "role": "vocals",
                     "origin": "separated" if prepared.get("separatedVocal") else "supplied",
                     "path": vocal, "offsetUs": 0})
    return rows


def create_here(destination, prepared, settings, stem_rows, *, packed=True, include_evidence=False, document=None):
    """The Python reference of `protoke project create`."""
    destination = Path(destination).resolve()
    master = Path(prepared["audio"]).resolve(strict=True)
    destination.mkdir(parents=False, exist_ok=False)
    success = False
    try:
        bundle = destination / MANIFEST
        records = {}
        copied = {}
        origins = {}

        def add(key, origin, relative, *, editable=False):
            if not origin or not Path(origin).is_file():
                return None
            source = Path(origin).resolve()
            origins.setdefault(str(source), key)
            digest = stem_evidence.identity(source)
            target = destination / relative if packed else source
            if packed:
                target.parent.mkdir(parents=True, exist_ok=True)
                previous = copied.get(digest) if not editable else None
                if previous:
                    try:
                        os.link(previous, target)
                    except OSError:
                        shutil.copyfile(source, target)
                else:
                    shutil.copyfile(source, target)
                if not editable:
                    copied[digest] = target
            external = not target.is_relative_to(destination)
            records[key] = {"sha256": digest, "editable": editable, "external": external,
                            "path": str(target) if external else target.relative_to(destination).as_posix()}
            return target

        # The existing studio opens this audio and uses the ordinary companion
        # and timing sidecar conventions. A safe common name also works on NTFS.
        name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", master.stem).strip(" .")[:96] or "Song"
        if re.fullmatch(r"(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])", name):
            name = "_" + name
        primary = add("master", master, name + master.suffix.lower())
        for key in ("lyrics", "cover"):
            source = prepared.get(key)
            if source and not (key == "cover" and prepared.get("defaultCover")):
                add(key, source, name + Path(source).suffix.lower())
                if key == "cover":
                    add("artwork-protection", Path(source).with_suffix(".protect.png"), name + ".protect.png")
        for suffix in SIDECARS:
            candidate = master.with_suffix(suffix)
            if packed and suffix == ".words.json" and prepared.get("rawTranscript"):
                candidate = prepared["rawTranscript"]
            add("timing" + suffix, candidate, name + suffix, editable=True)
        if packed:
            normalised_visuals = {key: settings[key] for key in
                ("automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode", "lyricFree",
                 "director", "directorIntensity", "directorCreativity", "directorAesthetic", "directorSeed",
                 "directorReducedMotion","directorGeneration","directorProfile","directorPitch","directorArtwork",
                 "directorReducedFlashing","directorLocks",
                 "directorLook","directorDance","directorSubjects","directorBankLeft","directorBankRight",
                 "directorBarHeight","directorBarBaseline","directorBarReach",
                 "directorMotion","directorAbsurdity","directorEffects")
                if key in settings}
            visual = primary.with_suffix(".visual.json")
            lyric_sync.write_json(visual, {"version": 1, "masterSHA256": records["master"]["sha256"],
                                          "settings": normalised_visuals})
            records["timing.visual.json"] = {"path": visual.name, "external": False,
                "editable": True, "sha256": stem_evidence.identity(visual)}
        performance = prepared.get("performance") or {}
        snapshot = primary.with_suffix(".performance.json")
        if packed and "timing.performance.json" in records:
            if not performance.get("lines"):
                try:
                    performance = json.loads(snapshot.read_bytes())
                except (ValueError, OSError):
                    performance = {}
            saved = dict(performance) if isinstance(performance, dict) else {}
            report = saved.get("report")
            if report and not Path(report).is_absolute():
                report = master.parent / report
            if include_evidence and add("analysis", report, "Evidence/acoustic.json"):
                saved["report"] = "Evidence/acoustic.json"
            else:
                saved["report"] = None
            lyric_sync.write_json(snapshot, saved)
            records["timing.performance.json"]["sha256"] = stem_evidence.identity(snapshot)
        vocal = (prepared.get("companions") or {}).get("vocals")
        stems = []
        for source in stem_rows:
            ident = source["id"]
            if ident == "master":
                continue
            if re.fullmatch(r"[a-zA-Z0-9_-]{1,48}", ident) is None:
                raise ValueError("The project contains an invalid stem identifier.")
            key = "stem-" + ident
            target = add(key, source.get("path"), "Stems/" + ident + Path(source["path"]).suffix.lower())
            if target:
                stems.append({"id": ident, "role": source["role"], "offsetUs": source.get("offsetUs", 0),
                              "origin": source.get("origin", "classified"), "asset": key,
                              "sha256": records[key]["sha256"], "path": records[key]["path"]})
        if packed and stems:
            lyric_sync.write_json(primary.with_suffix(".stems.json"), {
                "version": 1, "masterSHA256": records["master"]["sha256"], "stems": stems})
        elif not packed:
            add("stem-inventory", master.with_suffix(".stems.json"), "unused", editable=True)
        if vocal:
            for entry in stems:
                original = next(row["path"] for row in stem_rows if row["id"] == entry["id"])
                if Path(original).resolve() == Path(vocal).resolve() and entry["offsetUs"] == 0:
                    records["vocals"] = dict(records[entry["asset"]])
                    break
        if settings.get("director") and (direction := prepared.get("_directionSnapshot")):
            plan = destination/"Direction.json"
            lyric_sync.write_json(plan,direction)
            records["direction"] = {"path":plan.name,"external":False,"editable":False,
                                    "sha256":stem_evidence.identity(plan)}
        if document:
            saved = prepared_song.embed(document, destination / prepared_song.FOLDER, origins)
            records[prepared_song.ASSET] = {"path": saved.relative_to(destination).as_posix(), "external": False, "editable": False,
                                            "sha256": stem_evidence.identity(saved)}
        data = {"format": "protoke-project", "version": VERSION,
                "mode": "portable" if packed else "referenced", "assets": records,
                "settings": {key: value for key, value in settings.items() if key not in SETTING_EXCLUSIONS},
                "stems": stems, "analysisEvidence": "analysis" in records}
        lyric_sync.write_json(bundle, data)
        success = True
        return bundle
    finally:
        if not success:
            shutil.rmtree(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--verify", action="store_true", help="Verify checksums for all immutable media.")
    parser.add_argument("--relink", nargs=2, metavar=("ASSET", "FILE"))
    args = parser.parse_args()
    if args.relink:
        relink(args.manifest, *args.relink)
    _, issues = inspect(args.manifest, verify=args.verify)
    print(json.dumps({"issues": issues}, indent=2))
    return bool(issues)


if __name__ == "__main__":
    raise SystemExit(main())
