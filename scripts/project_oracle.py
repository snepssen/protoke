#!/usr/bin/env python3
"""Record the Python studio's answers for native project/discovery parity.

Creates synthetic fixture folders (corrupt and unusual projects, awkward file
names) under OUT/fixtures, finds every saved Protoke project under the
research tree, and writes OUT/oracle.json with what `portable_project`,
`track_assets` and `app.studio_assets` return for each. The native
`ProtokeProjectTests` compare against this file. Development tool only.

    PROTOKE_RESEARCH=/path/to/Research/Protoke python scripts/project_oracle.py --out ORACLE_DIR
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import portable_project  # noqa: E402
import track_assets  # noqa: E402

# The research tree that holds saved projects (set PROTOKE_RESEARCH).
RESEARCH = Path(os.environ.get("PROTOKE_RESEARCH", "research-data"))


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def outcome(call):
    try:
        return {"ok": call()}
    except (ValueError, OSError, KeyError, TypeError) as error:
        return {"error": str(error), "type": type(error).__name__}


def write(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data, ensure_ascii=False).encode())


def synthetic_projects(base: Path) -> list[Path]:
    audio = b"RIFF\x24\x00\x00\x00WAVEfmt "  # content only matters for its hash
    digest = sha(audio)
    other = sha(b"other")

    def asset(path, external=False, editable=False, digest=digest):
        return {"path": path, "sha256": digest, "external": external, "editable": editable}

    def project(**overrides):
        data = {"format": "protoke-project", "version": 1, "mode": "portable",
                "assets": {"master": asset("Song.wav")}, "settings": {"face": True, "font": "Inter", "outputDir": "/x", "cover": "/y"},
                "stems": []}
        data.update(overrides)
        return data

    cases = {
        "valid-portable": project(),
        "valid-version-float": project(version=1.0),
        "valid-version-true": project(version=True),
        "bad-version": project(version=2),
        "bad-format": project(format="something"),
        "bad-mode": project(mode="packed"),
        "settings-list": project(settings=[]),
        "no-master": project(assets={"cover": asset("Song.png")}),
        "too-many-assets": project(assets={"master": asset("Song.wav"), **{f"a{i}": asset(f"a{i}.png") for i in range(64)}}),
        "master-not-audio": project(assets={"master": asset("Song.png")}),
        "master-uppercase-ext": project(assets={"master": asset("Upper.WAV")}),
        "bad-digest": project(assets={"master": {**asset("Song.wav"), "sha256": "ABC"}}),
        "external-not-bool": project(assets={"master": {**asset("Song.wav"), "external": 0}}),
        "path-not-string": project(assets={"master": {**asset("Song.wav"), "path": 4}}),
        "escape-dotdot": project(assets={"master": asset("../Song.wav")}),
        "absolute-internal": project(assets={"master": asset("/tmp/Song.wav")}),
        "dot-only": project(assets={"master": asset(".")}),
        "empty-path": project(assets={"master": asset("")}),
        "colon-part": project(assets={"master": asset("a:b/Song.wav")}),
        "backslash-part": project(assets={"master": asset("a\\b.wav")}),
        "dot-segments": project(assets={"master": asset("./sub/./Song.wav")}),
        "double-slash": project(assets={"master": asset("sub//Song.wav")}),
        "external-in-portable": project(assets={"master": asset("/tmp/Song.wav", external=True)}),
        "referenced-external": project(mode="referenced", assets={"master": asset(str(base / "valid-portable" / "Song.wav"), external=True)}),
        "referenced-missing": project(mode="referenced", assets={"master": asset("/nonexistent/protoke/Song.wav", external=True)}),
        "missing-master": project(assets={"master": asset("Gone.wav")}),
        "changed-master": project(assets={"master": asset("Song.wav", digest=other)}),
        "changed-editable": project(assets={"master": asset("Song.wav"), "timing.words.json": asset("Song.words.json", editable=True, digest=other)}),
        "changed-cover": project(assets={"master": asset("Song.wav"), "cover": asset("Song.png", digest=other)}),
        "missing-analysis-only": project(assets={"master": asset("Song.wav"), "analysis": asset("Evidence/acoustic.json")}),
        "stems-valid": project(assets={"master": asset("Song.wav"), "stem-vocals": asset("Stems/vocals.wav")},
                               stems=[{"id": "vocals", "role": "vocals", "offsetUs": 0, "asset": "stem-vocals", "sha256": digest, "path": "Stems/vocals.wav"}]),
        "stems-no-path": project(assets={"master": asset("Song.wav"), "stem-vocals": asset("Stems/vocals.wav")},
                                 stems=[{"id": "vocals", "asset": "stem-vocals", "sha256": digest, "role": "vocals"}]),
        "stems-unknown-asset": project(stems=[{"id": "x", "asset": "stem-x", "sha256": digest}]),
        "stems-bad-digest": project(assets={"master": asset("Song.wav"), "stem-vocals": asset("Stems/vocals.wav")},
                                    stems=[{"id": "vocals", "asset": "stem-vocals", "sha256": None}]),
        "stems-not-list": project(stems={}),
        "symlink-escape": project(assets={"master": asset("link/Song.wav")}),
        "unicode-names": project(assets={"master": asset("Żółw – ß.wav"), "lyrics": asset("Żółw – ß.md", digest=sha(b"lyrics"))}),
        "duplicate-keys": None,
        "not-json": None,
        "not-object": None,
        "too-large": None,
    }
    folders = []
    for name, data in cases.items():
        folder = base / name
        folder.mkdir(parents=True, exist_ok=True)
        write(folder / "Song.wav", audio)
        write(folder / "Upper.WAV", audio)
        write(folder / "Song.png", b"png")
        write(folder / "Song.words.json", b"{}")
        write(folder / "Stems" / "vocals.wav", audio)
        write(folder / "Żółw – ß.wav", audio)
        write(folder / "Żółw – ß.md", b"lyrics")
        manifest = folder / portable_project.MANIFEST
        if name == "symlink-escape":
            outside = base / "_outside"
            write(outside / "Song.wav", audio)
            if not (folder / "link").exists():
                os.symlink(outside, folder / "link")
        if name == "duplicate-keys":
            text = json.dumps(project()).replace('"mode": "portable"', '"mode": "referenced", "mode": "portable"')
            write(manifest, text.encode())
        elif name == "not-json":
            write(manifest, b"{not json")
        elif name == "not-object":
            write(manifest, b"[1, 2]")
        elif name == "too-large":
            write(manifest, b" " * (4 * 1024 * 1024 + 1))
        else:
            write(manifest, data)
        folders.append(manifest)
    return folders


def synthetic_tracks(base: Path) -> list[Path]:
    names = ["Song.wav", "song.png", "SONG!.jpg", "Song (1).png", "Song.md", "Song.txt", "01 Song_(Vocals).wav",
             "other song_(Vocals).wav", "Song vox.flac", "Straße.wav", "STRASSE.png", "Ｓｏｎｇ２.md", "Song2.wav",
             "Żółw.wav", "żółw.TXT", ".hidden.wav", "a.b.wav", "a.b.jpeg", "Mixed.MP3", "mixed.Webp", "Solo.ogg",
             "Solo_Vocals.ogg", "Solo_vocal.wav", "12Solo vocals.wav", "x12Solo vocals.wav", "Duo.wav", "Duo.png", "Duo.jpg",
             "Duo.md", "Duo.rtf", "naïve café.m4a", "naive cafe.png", "Café.aiff", "Cafe\u0301.png", "Ⅻ.wav", "ⅻ.md", "under_score.wav",
             "underscore.png"]
    folder = base / "tracks"
    for name in names:
        write(folder / name, b"x")
    (folder / "Sub" / "Deeper").mkdir(parents=True, exist_ok=True)
    write(folder / "Sub" / "b.wav", b"x")
    write(folder / "Sub" / "A.flac", b"x")
    write(folder / "Sub" / "Deeper" / "c.ogg", b"x")
    write(folder / ".Hidden" / "d.wav", b"x")
    write(folder / "Folder.wav" / "inside.wav", b"x")
    if not (folder / "LinkDir").exists():
        os.symlink(folder / "Sub", folder / "LinkDir")
    write(folder / "Paste.wav", b"pasted audio")
    write(folder / "Paste.written-lyrics.json", {"text": "Hello there", "audioSHA256": sha(b"pasted audio")})
    write(folder / "Stale.wav", b"stale audio")
    write(folder / "Stale.written-lyrics.json", {"text": "Old", "audioSHA256": sha(b"different")})
    return sorted(p for p in folder.iterdir() if p.is_file() and p.suffix.lower() in track_assets.AUDIO_EXTS)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    fixtures = args.out / "fixtures"
    if fixtures.exists():
        shutil.rmtree(fixtures)
    manifests = synthetic_projects(fixtures / "projects")
    manifests += sorted(p for p in RESEARCH.rglob(portable_project.MANIFEST) if "/fixtures/" not in str(p))
    audios = synthetic_tracks(fixtures)
    audios += sorted({Path(row) for m in manifests if m.parent.parent.name != "projects"
                      for row in [outcome(lambda: portable_project.open_track(m)[0]["master"]).get("ok")] if row})
    for folder in (RESEARCH / "runs/e28/inputs/mom", RESEARCH / "runs/e27/inputs"):
        if folder.is_dir():
            audios += sorted(p for p in folder.rglob("*") if p.is_file() and p.suffix.lower() in track_assets.AUDIO_EXTS)

    import app  # noqa: E402  (after fixtures exist; importing starts nothing)

    def jsonable(value):
        return json.loads(json.dumps(value, ensure_ascii=False))

    projects = {}
    for manifest in manifests:
        projects[str(manifest)] = {
            "inspect": outcome(lambda: [i for i in portable_project.inspect(manifest)[1]]),
            "verify": outcome(lambda: [i for i in portable_project.inspect(manifest, verify=True)[1]]),
            "open": outcome(lambda: jsonable(dict(zip(("assets", "settings", "stems"), portable_project.open_track(manifest))))),
        }
    discovery = {str(a): outcome(lambda: jsonable(app.studio_assets(str(a)))) for a in audios}
    scans = {str(f): outcome(lambda: app.scan_audio_folder(str(f)))
             for f in [fixtures / "tracks", fixtures / "projects" / "valid-portable", RESEARCH / "runs/e28/inputs"]}
    stems = {n: track_assets.canonical_stem(n) for n in
             ["Straße", "ǅemal", "İstanbul", "ﬁne", "Ｆｕｌｌ", "a_b-c d", "Ⅻ", "½ time", "x²", "١٢٣", "ꙮ", "Song (Live)", "ΣΊΣΥΦΟΣ"]}
    reprs = {}
    for value in [0.1, 1.0, 1e16, 1e15, 123456789012345680.0, 1234567890123456.0, 1e-4, 1e-5, 0.000123, 2.5e-7, 1.7976931348623157e308,
                  5e-324, -0.0, -1.5, 100.0, 1e22, 0.30000000000000004, 299792.458, 43.21, 1/3, 2/3 * 1e-5, 9007199254740993.0, 1e100]:
        reprs[repr(value)] = value
    roundtrip = {}
    for manifest in manifests:
        for sidecar in [manifest, *manifest.parent.glob("*.json")]:
            if sidecar.is_file() and sidecar.stat().st_size < 4 * 1024 * 1024:
                raw = sidecar.read_bytes()
                try:
                    same = json.dumps(json.loads(raw), ensure_ascii=False).encode() == raw
                except ValueError:
                    continue
                roundtrip[str(sidecar)] = same
    write(args.out / "oracle.json", {"projects": projects, "discovery": discovery, "scans": scans,
                                     "canonicalStems": stems, "reprs": reprs, "roundtrip": roundtrip})
    print(f"{len(projects)} projects, {len(discovery)} tracks, {len(roundtrip)} JSON files "
          f"({sum(roundtrip.values())} byte-reproducible)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
