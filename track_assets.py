"""Discover a track's companion artwork and clean its Markdown lyrics."""

import os
import re
import unicodedata


AUDIO_EXTS = (".wav", ".mp3", ".m4a", ".flac", ".aiff", ".aif", ".ogg")
IMAGE_EXTS = (".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff")
LYRIC_EXTS = (".md", ".txt", ".rtf")

_STOP_HEADING = re.compile(
    r"^\s*(?:#{1,6}\s*)?\**(?:suno\s+)?style(?:\s+tags?)?\**\s*:?\s*$"
    r"|^\s*(?:#{1,6}\s*)?\**(?:negative|exclude)\s+tags?\**\s*:?\s*$",
    re.IGNORECASE,
)
_DIRECTIVE_LINE = re.compile(
    r"^\s*(?:#{1,6}\s*)?\[[^]]+\](?:\s*\([^)]*\))?\s*$"
)
_PARENTHETICAL_LINE = re.compile(r"^\s*\([^)]*\)\s*$")
_METADATA_LINE = re.compile(r"^\s*\**lyrics\**\s*:?\s*$", re.IGNORECASE)
_REMOVE_PUNCTUATION = str.maketrans("", "", ".,!?;:\"“”*()[]{}#_~`")


def canonical_stem(path):
    """Return a punctuation/case-insensitive filename stem."""
    stem = os.path.splitext(os.path.basename(path))[0]
    stem = unicodedata.normalize("NFKC", stem).casefold()
    return re.sub(r"[^\w]+", "", stem)


def companion_candidates(audio_path, extensions):
    """Prefer exact basename matches and expose ambiguous alternatives."""
    wanted = canonical_stem(audio_path)
    exact = os.path.splitext(os.path.basename(audio_path))[0].casefold()
    folder = os.path.dirname(audio_path) or "."
    try:
        names = sorted(os.listdir(folder), key=str.casefold)
    except OSError:
        return []
    matched, strict = [], []
    for name in names:
        path = os.path.join(folder, name)
        if (os.path.isfile(path) and name.lower().endswith(extensions)
                and canonical_stem(path) == wanted):
            matched.append(path)
            if os.path.splitext(name)[0].casefold() == exact:
                strict.append(path)
    return strict or matched


def find_companion(audio_path, extensions):
    paths = companion_candidates(audio_path, extensions)
    return paths[0] if len(paths) == 1 else None


#: How stem separators name the vocal they extract. UVR5 writes
#: "<track>_(Vocals).wav"; others use a plain suffix.
VOCAL_MARKERS = ("vocals", "vocal", "vox")


def vocal_candidates(audio_path):
    """A sibling vocal-only render of this track, if one was made.

    Nothing here separates stems. But a mouth driven by a lyric sheet cannot
    see wordless singing, and picking the voice out of a full mix is guesswork
    — so if the separation has already been done, use it.
    """
    # Underscores survive canonical_stem (they are word characters), and
    # separators put them everywhere, so flatten them for this comparison.
    def flat(path):
        return canonical_stem(path).replace("_", "")

    wanted = flat(audio_path)
    folder = os.path.dirname(audio_path) or "."
    try:
        names = sorted(os.listdir(folder), key=str.casefold)
    except OSError:
        return []
    matched = []
    for name in names:
        path = os.path.join(folder, name)
        if not (os.path.isfile(path) and name.lower().endswith(AUDIO_EXTS)):
            continue
        stem = flat(path)
        if stem == wanted:
            continue
        for marker in VOCAL_MARKERS:
            if not stem.endswith(marker):
                continue
            body = stem[:-len(marker)]
            # Separators often prefix a track number. Only a number may sit
            # in front — matching on containment alone pairs "song.wav" with
            # "other song_(Vocals).wav".
            if body == wanted or body.endswith(wanted) and body[:-len(wanted)].isdigit():
                matched.append(path)
                break
    return matched


def find_vocal_stem(audio_path):
    paths = vocal_candidates(audio_path)
    return paths[0] if len(paths) == 1 else None


def resolve_track_assets(audio_path):
    """Return auto-matched companion paths for one audio track."""
    candidates = {"cover": companion_candidates(audio_path, IMAGE_EXTS),
                  "lyrics": companion_candidates(audio_path, LYRIC_EXTS), "vocals": vocal_candidates(audio_path)}
    return {"audio": audio_path, **{key: paths[0] if len(paths) == 1 else None for key, paths in candidates.items()},
            "alternatives": {key: paths for key, paths in candidates.items() if len(paths) > 1}}


def clean_lyric_line(line):
    """Remove display-hostile punctuation without flattening contractions."""
    line = unicodedata.normalize("NFKC", line).strip()
    line = line.replace("’", "'").replace("‘", "'")
    line = re.sub(r"\[[^]]*\]", " ", line)
    line = line.replace("&", " and ").replace("/", " ")
    line = re.sub(r"[—–-]+", " ", line)
    line = line.translate(_REMOVE_PUNCTUATION)
    return " ".join(line.split())


def clean_reference_lines(lines):
    """Clean lyric lines and stop before prompt/style metadata."""
    cleaned = []
    after_directive = False
    for line in lines:
        if _STOP_HEADING.match(line):
            break
        if _METADATA_LINE.match(line):
            continue
        if _DIRECTIVE_LINE.match(line):
            after_directive = True
            continue
        # A parenthetical directly below a section marker is an arrangement
        # or delivery note. Parenthetical lines elsewhere can be sung backing
        # vocals, so retain those (for example, "(I can be anything)").
        if after_directive and _PARENTHETICAL_LINE.match(line):
            continue
        lyric = clean_lyric_line(line)
        if lyric:
            cleaned.append(lyric)
            after_directive = False
    return cleaned


def parse_track_lyrics(path):
    """Return one cleaned lyric track from a Suno-style Markdown file.

    The first non-empty line is treated as the title. Section markers and their
    following parenthetical arrangement notes are discarded, and parsing stops
    before style/negative/exclude tags. Source files are never modified.
    """
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        raw_lines = handle.read().splitlines()

    significant = [line.strip() for line in raw_lines if line.strip()]
    if not significant:
        raise ValueError(f"No lyrics found in {os.path.basename(path)}")
    title = clean_lyric_line(significant[0])
    if os.fspath(path).lower().endswith(".txt") and canonical_stem(significant[0]) != canonical_stem(path):
        title = os.path.splitext(os.path.basename(path))[0]
        lines = clean_reference_lines(significant)
    else:
        lines = clean_reference_lines(significant[1:])
    if not lines:
        raise ValueError(f"No sung lyric lines found in {os.path.basename(path)}")
    return {"title": title, "lines": lines}


def scan_audio_tree(folder):
    """Find supported audio below a chosen folder, including subfolders."""
    found = []
    for current, directories, names in os.walk(folder):
        directories[:] = sorted(
            (name for name in directories if not name.startswith(".")),
            key=str.casefold,
        )
        for name in sorted(names, key=str.casefold):
            if not name.startswith(".") and name.lower().endswith(AUDIO_EXTS):
                found.append(os.path.join(current, name))
    return found
