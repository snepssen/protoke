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
        "description": "Create karaoke and narration videos with timed lyrics, beat-reactive visuals and a protogen visor face. Native studios for Linux, macOS and Windows.",
        "og_description": "A local karaoke studio with editable lyric timing, beat-reactive effects and a vector-drawn protogen face.",
        "contact_note": 'Bug reports and shape critiques are equally welcome — the face got most of its improvements from someone describing exactly what looked off about it.',
        "subhead": "Turn audio and artwork into karaoke or narration videos. Time the lyrics, set the look, and add a protogen visor that mouths the words. Work locally in the native studio for Linux, macOS or Windows, in the web studio, or from the command line.",
        "stats": [
            "<b>14</b> dials shape the face",
            "<b>11</b> expressions",
            "<b>4</b> transcription engines, one free everywhere",
            "<b>0.5×</b> playback for timing lyrics",
            "<b>Local</b> transcription and rendering",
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
        "heading": "From a folder of songs to finished videos",
        "body": "app.html",
    },
    {
        "id": "install",
        "jump": "Install",
        "eyebrow": "Get it",
        "heading": "Run Protoke on your desktop",
        "body": "install.html",
    },
    {"folds": True},
    {"grid": True},
    ],
    "footer": [
        "Protoke is MIT licensed. Source audio, lyric sheets and rendered videos are yours and stay outside the repository.",
    ],
}
