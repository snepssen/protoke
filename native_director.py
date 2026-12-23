"""The native Auto Director planner and compiler, when the app bundles them.

`protoke director plan` (macos/Sources/ProtokeDirector) answers the same plan
and enhanced structure as `director.plan26` and `Inputs.from_analysis`, byte
for byte on the recorded oracle (scripts/director_oracle.py). The studio uses
it when PROTOKE_DIRECTOR_CLI names the tool and keeps the Python planner as
the fallback for any failure, so a missing or broken tool never blocks a plan.

`protoke director compile` answers the layers and signals of
`director.compile_plan` the same way (scripts/composition_oracle.py). It names
the generated images but does not draw them; that still happens here.
"""
import json
import os
import subprocess
from pathlib import Path

DRAWING = {"backdrop": "backdrop", "motif_image": "motif_image", "soft_light": "soft_light",
           "glyph_image": "glyph_image", "slate": "_slate"}


def available():
    cli = os.environ.get("PROTOKE_DIRECTOR_CLI")
    return bool(cli) and os.path.isfile(cli) and os.access(cli, os.X_OK)


def run_raw(group, command, request, timeout):
    """The bytes the tool answers, or None for any failure."""
    if not available():
        return None
    try:
        data = json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
        result = subprocess.run([os.environ["PROTOKE_DIRECTOR_CLI"], group, command, "-"], input=data,
                                capture_output=True, timeout=timeout, check=False)
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        return None
    return result.stdout if result.returncode == 0 else None


def run(group, command, request, timeout):
    """The tool's JSON answer, or None for any failure."""
    try:
        answer = json.loads(run_raw(group, command, request, timeout) or b"null")
    except ValueError:
        return None
    return answer if isinstance(answer, dict) else None


def plan(request, timeout=30):
    """`{"plan", "structure", "summary"}` from the native planner, or None."""
    answer = run("director", "plan", request, timeout)
    if answer is None or not isinstance(answer.get("plan"), dict) \
            or not isinstance(answer.get("structure"), dict) or not isinstance(answer.get("summary"), str):
        return None
    return answer


def compile_plan(plan, structure, *, cover=None, lyrics=None, face=None, equaliser=None, artwork=None,
                 acoustic=None, cache, duration, timeout=30):
    """`director.compile_plan(...)` from the native compiler, or None."""
    if not cache or not available():
        return None
    cache = Path(cache)
    text = lambda path: str(path) if path else None  # noqa: E731
    answer = run("director", "compile", {"plan": plan, "structure": structure, "cover": text(cover), "lyrics": text(lyrics),
                              "face": text(face), "equaliser": text(equaliser), "artwork": artwork,
                              "acoustic": bool(acoustic), "cache": str(cache), "duration": duration}, timeout)
    if answer is None or not all(isinstance(answer.get(key), list) for key in ("layers", "signals", "assets")):
        return None
    assets = answer["assets"]
    if not all(isinstance(a, dict) and a.get("function") in DRAWING and isinstance(a.get("arguments"), list)
               and isinstance(a.get("path"), str) and Path(a["path"]).parent == cache and a["path"].endswith(".png")
               for a in assets):
        return None
    import director
    for a in assets:
        path = Path(a["path"])
        if not path.is_file():
            path.parent.mkdir(parents=True, exist_ok=True)
            director._png(path, getattr(director, DRAWING[a["function"]])(*a["arguments"]))
    return answer["layers"], answer["signals"]
