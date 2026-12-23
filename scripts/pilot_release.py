"""Qualify the acoustic helper of a signed release, and write its seal.

The app runs the acoustic pilot only when the helper, its models and eSpeak NG
are the exact files of a sealed E24 qualification. Signing a release changes
the helper's bytes, so the seal of the local build does not cover it. This does
not loosen that check: it repeats E24's own qualification on the helper inside
the finished app and seals that file.

    python scripts/pilot_release.py Protoke.app --qualified HELPER --work FOLDER --models FOLDER

1. The app's signature verifies, and the helper is part of it.
2. Without its signature, the helper is the qualified program, byte for byte.
3. `research/e24/parity24.py` runs in full on the signed helper: the archive
   (1,616 words) and the five fresh recordings.
4. `research/e24/qualify24.py` checks those reports and writes the seal below
   `--models`, with the signature, architecture and runtime it was made for.
5. The app's own check accepts the helper with that seal.

It needs the research archive (PROTOKE_RESEARCH) and numpy, scipy and soundfile.
It takes about a minute.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RESEARCH = Path(os.environ.get("PROTOKE_RESEARCH", "research-data"))


#: The helper that passed E24. A new one needs a qualification pass, and changes these with it.
QUALIFIED_HELPER = "fbf2e3aa00da2d9abc8ac55b7be00ba59f711df2c2469f9e12aa2a8cb17adcba"
QUALIFIED_PROGRAM = "5d5c8724009eb8433cd408cfc5cda3a7daeb402a2f4747b8b1878c31f927c8c9"
#: The E24 scripts with the folders they import from, on this script's Python.
HARNESS = f'source ./env.sh && PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD:$PYTHONPATH" exec "{sys.executable}" -c "$0" "$@"'


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def program_digest(path):
    """SHA-256 of a thin 64-bit Mach-O file without its code signature.

    Left out is only what signing writes: the signature itself, its load
    command, and the size of the segment that holds it. Everything that runs,
    and every other load command, counts."""
    data = bytearray(Path(path).read_bytes())
    if data[:4] != b"\xcf\xfa\xed\xfe":
        raise ValueError(f"{path} is not a thin 64-bit Mach-O program.")
    commands, end, at = struct.unpack_from("<I", data, 16)[0], len(data), 32
    signed = False
    for _ in range(commands):
        kind, size = struct.unpack_from("<II", data, at)
        if kind == 0x1D:                                        # LC_CODE_SIGNATURE
            end, length = struct.unpack_from("<II", data, at + 8)
            if end + length != len(data):
                raise ValueError(f"{path} has data after its signature.")
            data[at + 8:at + 16] = bytes(8)
            signed = True
        elif kind == 0x19 and data[at + 8:at + 24].rstrip(b"\0") == b"__LINKEDIT":
            data[at + 32:at + 40] = bytes(8)                    # vmsize
            data[at + 48:at + 56] = bytes(8)                    # filesize
        at += size
    if not signed:
        raise ValueError(f"{path} is not signed.")
    return hashlib.sha256(data[:end]).hexdigest()


def signature(path):
    text = subprocess.run(["codesign", "-dvvv", path], check=True, capture_output=True, text=True).stderr
    def field(name):
        found = re.search(rf"^{name}=(.*)$", text, re.M)
        return found and found[1]
    team = field("TeamIdentifier")
    return {"cdhash": field("CDHash"), "kind": "ad-hoc" if field("Signature") == "adhoc" else "developer-id",
            "team": team if team != "not set" else None, "hardened": bool(re.search(r"flags=\S*runtime", text))}


def run_parity(helper, work):
    """E24's scripts, unchanged, with this helper and their reports in `work`."""
    runs = RESEARCH / "runs"
    shutil.copyfile(runs / "e24/ownership.json", work / "ownership.json")
    code = ("import sys; from pathlib import Path; import parity24 as p; p.BIN=Path(sys.argv[1]); p.OUT=Path(sys.argv[2]);"
            "p.archive(p.Overlay()) if sys.argv[3]=='archive' else p.fresh(p.Models(),p.Overlay())")
    jobs = []
    for part in ("archive", "fresh"):
        log = (work / f"{part}.log").open("w")
        jobs.append((part, subprocess.Popen(["bash", "-c", HARNESS, code, helper, work, part],
                                            cwd=ROOT / "research/e24", stdout=log, stderr=subprocess.STDOUT)))
    failed = [part for part, job in jobs if job.wait()]
    if failed:
        raise ValueError(f"The E24 {' and '.join(failed)} comparison did not finish. See {work}.")


def seal(helper, work, models):
    code = ("import sys; from pathlib import Path; import parity24 as p; p.OUT=Path(sys.argv[2]); import qualify24 as q;"
            "q.OUT=p.OUT; q.qualify(Path(sys.argv[3]),Path(sys.argv[1]))")
    subprocess.run(["bash", "-c", HARNESS, code, helper, work, models],
                   cwd=ROOT / "research/e24", check=True)
    return models / "acoustic-pilot-e24/qualification.json"


def qualify(app, qualified, work, models):
    helper = app / "Contents/MacOS/protokepilot"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    if digest(qualified) != QUALIFIED_HELPER or program_digest(helper) != QUALIFIED_PROGRAM:
        raise ValueError("The helper in this app is not the qualified program. Its acoustic code needs a qualification pass of its own.")
    if (models / "acoustic-pilot-e24").exists():
        raise ValueError(f"{models} already holds a qualification. Choose an empty folder.")
    work.mkdir(parents=True)
    run_parity(helper, work)
    path = seal(helper, work, models)
    record = json.loads(path.read_text())
    record["release"] = {"program": program_digest(helper), "qualifiedHelper": digest(qualified), "signature": signature(helper),
                         "architecture": platform.machine(), "system": platform.mac_ver()[0], "projection": record["projection"]}
    path.write_text(json.dumps(record, indent=1) + "\n")
    accepted = subprocess.run([app / "Contents/MacOS/protoke", "acoustic-status", "--helper", helper, "--models", path.parent],
                              capture_output=True, text=True)
    if accepted.returncode or json.loads(accepted.stdout).get("ready") is not True:
        raise ValueError(f"The app refuses its own helper: {accepted.stdout or accepted.stderr}")
    return {"status": "qualified", "helperSHA256": digest(helper), "programSHA256": record["release"]["program"],
            "sealSHA256": digest(path)}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    for name in ("qualified", "work", "models"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    options = parser.parse_args()
    try:
        print(json.dumps(qualify(*(value.resolve() for value in (options.app, options.qualified, options.work, options.models))), indent=1))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Not qualified. {error}")


if __name__ == "__main__":
    main()
