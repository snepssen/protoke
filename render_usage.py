"""Local export history and reusable render looks."""

from __future__ import annotations

from collections import Counter
from contextlib import closing, contextmanager
import hashlib
import json
from pathlib import Path
import sqlite3


FOCUS_KEYS = ("lyricDisplay", "focusX", "focusY", "focusAlign", "focusWidth", "focusSize", "focusAhead", "focusCount", "focusFlow", "focusNextPlace",
              "focusNextX", "focusNextY", "focusNextSize", "focusSpacing", "focusOpacity", "focusLinger")
LOOK_KEYS = (
    "format", "lyricPalette", "accent", "active", "inactive", "activeColors",
    "effectColors", "font", "sizeMode", "smartSize", "spacing", "lineCount",
    "lyricPosition", "visualMode", "extremeMode", "partyEffect", "bpm",
    "motionControls",
    "waveform", "faceColor", "facePlacement", "faceScale", "faceGlow",
    "faceMotion", "faceVocals", "faceStyle", "faceColumns", "faceBlink",
    "faceDials", "faceExpression", "separateVocals", "separationQuality",
    "automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode",
)

SCHEMA = """
CREATE TABLE IF NOT EXISTS looks (
    id TEXT PRIMARY KEY, settings TEXT NOT NULL, uses INTEGER NOT NULL,
    last_used TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS recent (
    id INTEGER PRIMARY KEY, look_id TEXT NOT NULL, at TEXT NOT NULL,
    effects TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS effects (
    effect TEXT PRIMARY KEY, uses INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS presets (
    name TEXT PRIMARY KEY COLLATE NOCASE, look_id TEXT NOT NULL
);
"""


def whole(text):
    """A saved look. One without the choice was saved with lines, and applying it leaves Fixed Focus."""
    settings = json.loads(text)
    settings.setdefault("lyricDisplay", "lines")
    return settings


class Store:
    def __init__(self, path):
        self.path = Path(path)

    @contextmanager
    def connect(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(self.path, timeout=5)) as db:
            db.executescript(SCHEMA)
            with db:
                yield db

    @staticmethod
    def look(settings):
        look = {key: settings[key] for key in LOOK_KEYS if key in settings}
        if look.get("visualMode") != "party":
            # Remember the look as used, regardless of disabled Party controls.
            look.update(partyEffect="shuffle", extremeMode=False, bpm=0)
        if look.get("automationPreset") in (None, "off") and not look.get("automationRoutes"):
            for key in ("automationPreset", "automationIntensity", "automationRoutes", "acousticQuality", "stemMode"):
                look.pop(key, None)
        if settings.get("lyricDisplay") == "focus":
            # A look with lines stays the look it was before there was a choice.
            look.update({key: settings[key] for key in FOCUS_KEYS if key in settings})
        data = json.dumps(look, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
        return hashlib.sha256(data.encode("utf-8")).hexdigest(), data

    def record(self, settings, effects):
        ident, data = self.look(settings)
        shown = list(dict.fromkeys(effects))
        with self.connect() as db:
            at = db.execute("SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now')").fetchone()[0]
            db.execute("""
                INSERT INTO looks VALUES (?, ?, 1, ?)
                ON CONFLICT(id) DO UPDATE SET uses = uses + 1, last_used = excluded.last_used
                """, (ident, data, at))
            db.execute("INSERT INTO recent (look_id, at, effects) VALUES (?, ?, ?)",
                       (ident, at, json.dumps(shown)))
            db.executemany("""
                INSERT INTO effects VALUES (?, 1)
                ON CONFLICT(effect) DO UPDATE SET uses = uses + 1
                """, [(effect,) for effect in shown])
            db.execute("DELETE FROM recent WHERE id NOT IN (SELECT id FROM recent ORDER BY id DESC LIMIT 30)")

    def snapshot(self):
        with self.connect() as db:
            db.execute("BEGIN")
            looks = [{"id": ident, "settings": whole(settings), "count": uses}
                     for ident, settings, uses in db.execute(
                         "SELECT id, settings, uses FROM looks WHERE uses > 0 ORDER BY uses DESC, last_used DESC, id")]
            effects = [{"key": name, "count": count} for name, count in db.execute(
                "SELECT effect, uses FROM effects ORDER BY uses DESC, effect")]
            presets = [{"name": name, "settings": whole(settings)}
                       for name, settings in db.execute(
                           "SELECT presets.name, looks.settings FROM presets "
                           "JOIN looks ON looks.id = presets.look_id ORDER BY presets.name")]
            recent = [{"at": at, "settings": whole(settings), "effects": json.loads(shown)}
                      for at, settings, shown in db.execute(
                          "SELECT recent.at, looks.settings, recent.effects FROM recent "
                          "JOIN looks ON looks.id = recent.look_id ORDER BY recent.id DESC LIMIT 8")]
        choices = Counter()
        for look in looks:
            settings = look["settings"]
            controls = settings.get("motionControls")
            if settings.get("visualMode") == "party" and (controls is None or controls.get("frame")):
                choices[settings.get("partyEffect", "shuffle")] += look["count"]
        return {"total": sum(look["count"] for look in looks), "popular": looks[:6],
                "choices": [{"key": key, "count": count} for key, count in choices.most_common()],
                "effects": effects, "presets": presets, "recent": recent}

    def save_preset(self, name, look_id=None, *, settings=None):
        name = name.strip() if isinstance(name, str) else ""
        if not name or len(name) > 48:
            raise ValueError("Enter a preset name up to 48 characters.")
        with self.connect() as db:
            if settings is not None:
                look_id, data = self.look(settings)
                db.execute("INSERT OR IGNORE INTO looks VALUES (?, ?, 0, '')", (look_id, data))
            if not isinstance(look_id, str) or not db.execute(
                    "SELECT 1 FROM looks WHERE id = ?", (look_id,)).fetchone():
                raise ValueError("That render look is no longer available.")
            try:
                db.execute("INSERT INTO presets VALUES (?, ?)", (name, look_id))
            except sqlite3.IntegrityError as exc:
                raise ValueError("A preset with that name already exists.") from exc
