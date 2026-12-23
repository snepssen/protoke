"""Protoke's page, as content.

The chrome — head, rail, header, jump navigation, ecosystem grid, footer —
is build.py's, shared byte-identically with every other project here. What is
in this file is what belongs to this page alone.

Each section names an HTML partial under `sections/`, so its markup stays
markup in a file an editor understands. build.py also takes structured blocks,
which siphon's page uses, for content regular enough to be worth it.
"""

PAGE = {
    "meta": {
        "slug": "protoke",
        "name": "Protoke",
        "title": "Protoke",
        "license": "MIT",
        "fonts": "fonts.css",
        "description": "Turn a song into a karaoke video on your own computer. Protoke times the words, arranges the visuals and can add a singing protogen face. For macOS, Linux and Windows.",
        "og_description": "A local karaoke studio: it listens to a song, times the words and arranges the video.",
        "contact_note": 'Bug reports and shape critiques are equally welcome — the face got most of its improvements from someone describing exactly what looked off about it.',
        "subhead": "Give Protoke a song and it makes a karaoke video: it writes down the words, times them and arranges the picture to the music. Correct anything you like, add artwork or a protogen face that sings along, and export. Everything runs on your own computer.",
        "stats": [
            "<b>14</b> dials shape the face",
            "<b>11</b> expressions",
            "<b>4</b> ways to highlight: word, syllable, sound or adaptive",
            "<b>1</b> engine for macOS, Linux and Windows",
            "<b>Local</b> recognition and rendering",
        ],
        "scripts": ["face-loop.js", "site.js"],
    },
    "sections": [
    {
        "id": "demo",
        "jump": "Demo",
        "eyebrow": "Twenty-eight seconds",
        "heading": "Everything moving here was written into a subtitle file",
        "body": "demo.html",
    },
    {
        "id": "how",
        "jump": "How",
        "eyebrow": "Why it works this way",
        "heading": "A face is cheaper as geometry than as pictures",
        "fold": True,
        "teaser": 'The face is vector drawing commands in a second subtitle track, burned in by the ffmpeg pass that draws the lyrics anyway.',
        "body": "how.html",
    },
    {
        "id": "face",
        "jump": "The face",
        "eyebrow": "The face",
        "heading": "Eleven expressions, no sprite sheet",
        "fold": True,
        "teaser": 'Expressions are points in a space of fourteen dials, so anything between two of them is a valid face.',
        "body": "face.html",
    },
    {
        "id": "app",
        "jump": "Studio",
        "eyebrow": "The studio",
        "heading": "From a song to a finished video",
        "body": "app.html",
    },
    {
        "id": "install",
        "jump": "Install",
        "eyebrow": "Get it",
        "heading": "Build Protoke for your desktop",
        "body": "install.html",
    },
    {"folds": True},
    {"grid": True},
    ],
    "footer": [
        "Protoke is MIT licensed. Source audio, lyric sheets and rendered videos are yours and stay outside the repository.",
    ],
}
