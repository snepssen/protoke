"""Protoke's page, as content.

The chrome — head, rail, header, jump navigation, ecosystem grid, footer —
is build.py's, shared byte-identically with every other project here. What is
in this file is what belongs to this page alone.

Each section names an HTML partial under `sections/`, so its markup stays
markup in a file an editor understands.

The pictures are the Mac app's own window and the clips are its own exports.
website.md says how to make them again.
"""

from pathlib import Path

SECTIONS = Path(__file__).resolve().parent / "sections"

PAGE = {
    "meta": {
        "slug": "protoke",
        "name": "Protoke",
        "title": "Protoke: karaoke videos from your songs, on your own computer",
        "license": "MIT",
        "fonts": "fonts.css",
        "description": "Turn a song into a karaoke video on your own computer. Protoke times the words, builds a light show from the music and can add a glowing face that sings along. For macOS, with previews for Linux and Windows.",
        "og_description": "Give it a song and get a karaoke video: timed words, a light show made from the music, and a face that sings along.",
        "contact_note": "Bug reports and strong opinions about faces are equally welcome. The face got most of its improvements from someone describing exactly what looked off about it.",
        "subhead": "Give Protoke a song and get a karaoke video. It writes down the words, times each one and builds a light show from the music, with a glowing face that sings along if you like.",
        "stats": [
            "<b>Free</b> and open source",
            "<b>On your computer</b>: no account, no upload",
            "<b>1080p at 60 fps</b>, landscape or portrait",
        ],
        "scripts": ["site.js"],
        "folds": {"eyebrow": "In depth", "heading": "For the curious", "jump": "In depth"},
    },
    "header_blocks": [
        {"kind": "raw", "html": (SECTIONS / "hero.html").read_text(encoding="utf-8").rstrip("\n")},
    ],
    "sections": [
    {
        "id": "studio",
        "jump": "Studio",
        "eyebrow": "The studio",
        "heading": "From a song to a finished video",
        "body": "studio.html",
    },
    {
        "id": "director",
        "jump": "Auto Director",
        "eyebrow": "Auto Director",
        "heading": "It plays your song like a stage show",
        "body": "director.html",
    },
    {
        "id": "lyrics",
        "jump": "Lyrics",
        "eyebrow": "Lyrics",
        "heading": "Your words stay your words",
        "body": "lyrics.html",
    },
    {
        "id": "face",
        "jump": "The face",
        "eyebrow": "The face",
        "heading": "Eleven moods, and everything in between",
        "body": "face.html",
    },
    {
        "id": "install",
        "jump": "Install",
        "eyebrow": "Get it",
        "heading": "Install Protoke",
        "body": "install.html",
    },
    {
        "id": "prepare",
        "heading": "What happens when you press Prepare",
        "fold": True,
        "teaser": "Seven steps between a sound file and a timed, arranged song.",
        "body": "prepare.html",
    },
    {
        "id": "platforms",
        "heading": "What runs where",
        "fold": True,
        "teaser": "Three windows, one engine, and what has been tested on each system.",
        "body": "platforms.html",
    },
    {
        "id": "source",
        "heading": "Build it from source",
        "fold": True,
        "teaser": "One command per system, with Swift 6 and FFmpeg installed.",
        "body": "source.html",
    },
    {"folds": True},
    {"grid": True},
    ],
    "footer": [
        "Protoke is MIT licensed. Your songs, lyrics and videos stay yours, and stay on your computer.",
        "The song and artwork on this page are “Calm Before the Boom” by Sir Snepssen. They are not covered by the MIT licence.",
    ],
}
