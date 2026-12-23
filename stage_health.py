"""What each analysis stage did for a song, and what this installation can run.

A prepared song is usable even when an optional stage did not run, so every
stage says so itself. The statuses are part of the studio contract; the
sentences are for people. Details never hold paths, lyrics or raw errors.
"""

SUCCEEDED = "succeeded"                 # ran on this recording now
REUSED = "reused"                       # a saved result for the same inputs
DISABLED = "disabled"                   # the user's choice
KEPT = "kept"                           # skipped so saved timing or a saved look stays as it was
NOT_NEEDED = "not-needed"               # nothing for this stage to work on
FALLBACK = "fallback"                   # a safe substitute was used
MODEL_ABSENT = "model-absent"
MODEL_INCOMPATIBLE = "model-incompatible"
RUNTIME_ABSENT = "runtime-absent"
RUNTIME_INCOMPATIBLE = "runtime-incompatible"
QUALIFICATION = "qualification-mismatch"
FAILED = "failed"
READY = "ready"                         # inventory only: can run

STATUSES = (SUCCEEDED, REUSED, DISABLED, KEPT, NOT_NEEDED, FALLBACK, MODEL_ABSENT, MODEL_INCOMPATIBLE,
            RUNTIME_ABSENT, RUNTIME_INCOMPATIBLE, QUALIFICATION, FAILED)
RAN = (SUCCEEDED, REUSED)
#: Not a shortfall: the stage did its work, or was not meant to run.
EXPECTED = (*RAN, DISABLED, KEPT, NOT_NEEDED)

TITLES = {
    "vocals": "Vocal source",
    "recognition": "Speech recognition",
    "music": "Music-aware timing and vocal events",
    "phonemes": "Sounds inside words",
    "pilot": "Experimental acoustic pilot",
}

FACTS = {"runtime": str, "model": str, "engine": str, "words": int, "wordsWithSounds": int, "events": int,
         "eventsWithoutWords": int, "profile": dict}


class Stages:
    """One record per stage, in the order they ran. The last report wins."""

    def __init__(self):
        self.records = {}

    def reporter(self, stage):
        return lambda status, detail="", **facts: self.report(stage, status, detail, **facts)

    def report(self, stage, status, detail="", **facts):
        if status not in STATUSES:
            raise ValueError(f"Unknown stage status {status}.")
        # Clients decode these by type: one odd value would make the whole song unreadable.
        if not all(isinstance(facts.get(key), (kind, type(None))) for key, kind in FACTS.items()):
            raise TypeError("A stage fact has the wrong type.")
        self.records[stage] = {"stage": stage, "title": TITLES[stage], "status": status, "detail": detail,
                               **{key: value for key, value in facts.items() if value is not None}}

    def rows(self):
        return [self.records[stage] for stage in TITLES if stage in self.records]


def incomplete(rows):
    """Stages that were meant to run and did not."""
    return [row for row in rows if row["status"] not in EXPECTED]


def summary(rows):
    missing = incomplete(rows)
    if missing:
        return "Prepared without: " + ", ".join(row["title"][0].lower() + row["title"][1:] for row in missing) + "."
    return "Every analysis stage that was switched on has run."


def runtime_state(report):
    """A tool's own answer to `runtime` as (status, version)."""
    if report.get("version"):
        return READY, report["version"]
    return (RUNTIME_INCOMPATIBLE if report.get("found") else RUNTIME_ABSENT), None


def model_state(folders, files, verified):
    """Whether pinned files are missing, or present but not the pinned ones."""
    found = False
    for folder in folders:
        present = [(folder / name).is_file() for name in files]
        if all(present) and all(verified(folder / name, sha) for name, sha in files.items()):
            return READY
        found |= any(present)
    return MODEL_INCOMPATIBLE if found else MODEL_ABSENT
