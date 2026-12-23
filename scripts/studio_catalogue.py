"""Write the fixed part of the studio's start-up answer for the native backend.

Defaults, option lists, face dials and engine descriptions are still decided in
the Python modules. This copies them into StudioCatalogue.swift, so the app can
open without Python and the two cannot drift: tests/test_studio_backend.py fails
when the file is out of date.

    python scripts/studio_catalogue.py [--check]
"""
import json
from pathlib import Path
import sys
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import acoustic_performance  # noqa: E402
import app  # noqa: E402
import components  # noqa: E402
import diagnostics  # noqa: E402
import face_expression  # noqa: E402
import face_performance  # noqa: E402
import face_presets  # noqa: E402
import face_render  # noqa: E402
import director_inputs  # noqa: E402
import party_motion  # noqa: E402
import platform_support  # noqa: E402
import separate  # noqa: E402
import transcribe  # noqa: E402
import video_formats  # noqa: E402
import visual_automation  # noqa: E402
from separate import uvr  # noqa: E402

TARGET = ROOT / "macos/Sources/ProtokeBackend/StudioCatalogue.swift"
SYSTEMS = {"macos": "IS_MACOS", "windows": "IS_WINDOWS", "linux": "IS_LINUX"}


def per_system(answer):
    result = {}
    for system in SYSTEMS:
        flags = {flag: name == system for name, flag in SYSTEMS.items()}
        with mock.patch.multiple(platform_support, **flags):
            result[system] = answer()
    return result


def engine(kind):
    return {"name": kind.name, "label": kind.label, "detail": kind.detail, "installHint": kind.install_hint,
            "priority": kind.priority}


def catalogue():
    return {
        # The typeface is the one default that differs between systems.
        "defaults": {key: value for key, value in app.DEFAULTS.items() if key != "font"},
        "options": {
            "formats": video_formats.VIDEO_FORMATS, "motionDefaults": app.MOTION_DEFAULTS,
            "motionOptions": party_motion.EFFECT_LABELS, "automationPresets": visual_automation.PRESETS,
            "facePlacements": list(face_render.PLACEMENTS), "facePlacementRatios": face_render.PLACEMENTS,
            "faceStyles": list(face_render.STYLES), "directorProfiles": list(director_inputs.PROFILES),
            "visorProfiles": list(face_performance.PROFILES),
            "faceDials": {"eye": face_presets.EYE_DIALS, "mouth": face_presets.MOUTH_DIALS, "face": face_presets.FACE_DIALS},
        },
        "systems": per_system(lambda: {"font": platform_support.default_font(), "fonts": platform_support.font_choices(),
                                       "ffmpegHint": platform_support.ffmpeg_install_hint()}),
        "expressions": [{"name": name, "label": spec["label"], "face": spec["face"], "builtin": True,
                         "dials": face_presets.from_expression(name)} for name, spec in face_expression.EXPRESSIONS.items()],
        "defaultExpression": face_expression.DEFAULT_EXPRESSION,
        "engines": [{**engine(kind), "model": transcribe.cache_identity(kind.name)["model"]} for kind in transcribe.ENGINES],
        "separators": [{**engine(kind), "requires": requires} for kind, requires in (
            (separate.UvrEngine, uvr.UvrEngine.REQUIRES), (separate.DemucsEngine, (("demucs", "demucs"),)))],
        "separationModels": sorted(uvr.MODELS.values()),
        "musicModelMB": acoustic_performance.SIZE_MB,
        "components": list(components.SETUP),
        "events": {code: list(event) for code, event in diagnostics.EVENTS.items()},
        "supportFields": diagnostics.SUPPORT_FIELDS,
    }


def source():
    text = json.dumps(catalogue(), ensure_ascii=False, indent=1)
    assert '"""#' not in text
    return ("// Written by scripts/studio_catalogue.py from the Python modules. Do not edit.\n\n"
            "enum StudioCatalogue {\n    static let json = #\"\"\"\n" + text + "\n\"\"\"#\n}\n")


if __name__ == "__main__":
    if "--check" in sys.argv:
        sys.exit(None if TARGET.is_file() and TARGET.read_text(encoding="utf-8") == source() else "StudioCatalogue.swift is out of date.")
    TARGET.parent.mkdir(parents=True, exist_ok=True)
    TARGET.write_text(source(), encoding="utf-8")
