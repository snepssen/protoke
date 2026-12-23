"""Native project saving, when the app bundles it.

`protoke project create` (macos/Sources/ProtokeProject/ProjectWriter.swift) writes the
same folder as `portable_project.create`, byte for byte (scripts/project_save_oracle.py).
Any failure leaves nothing behind and is handed to Python, whose message the user sees.
"""
import os
from pathlib import Path

import native_director

PREPARED = ("audio", "lyrics", "cover", "rawTranscript")
TIMEOUT = 1800  # a project copies whole recordings, perhaps to a slow disk


def create(destination, prepared, settings, stems, *, packed, include_evidence, direction, document=None):
    """The manifest of the new project, or None."""
    def path(value):
        return os.path.abspath(value) if value else None

    try:
        performance = prepared.get("performance") or {}
        request = {
            "destination": str(destination), "packed": bool(packed), "includeEvidence": bool(include_evidence),
            "settings": settings, "direction": direction, "document": path(document),
            "prepared": {**{key: path(prepared.get(key)) for key in PREPARED},
                         "defaultCover": bool(prepared.get("defaultCover")),
                         "performance": performance if performance.get("lines") else None,
                         "vocals": path((prepared.get("companions") or {}).get("vocals"))},
            "stems": [{**{key: row[key] for key in ("id", "role", "offsetUs", "origin") if key in row}, "path": path(row["path"])}
                      for row in stems]}
    except (AttributeError, KeyError, TypeError):
        return None
    answer = native_director.run("project", "create", request, TIMEOUT)
    manifest = answer.get("manifest") if answer else None
    return Path(manifest) if isinstance(manifest, str) and os.path.isfile(manifest) else None
