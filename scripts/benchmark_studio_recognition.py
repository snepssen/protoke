#!/usr/bin/env python3
"""Time the normal studio API against local, writable scratch songs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from urllib.request import Request, urlopen


def memory_bytes(root):
    rows = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss="], text=True)
    graph = {}
    for fields in map(str.split, rows.splitlines()):
        pid, parent, rss = map(int, fields)
        graph.setdefault(parent, []).append((pid, rss))
    children = [root]
    kibibytes = next((rss for group in graph.values() for pid, rss in group if pid == root), 0)
    while children:
        for pid, rss in graph.get(children.pop(), ()):
            kibibytes += rss
            children.append(pid)
    return kibibytes * 1024


def run(server, worker, paths, mix_only, engine):
    def request(endpoint, body=None):
        data = json.dumps(body).encode() if body is not None else None
        query = Request(server["url"] + "/" + endpoint, data=data,
                        headers={"X-Protoke-Token": server["token"], "Content-Type": "application/json"})
        with urlopen(query, timeout=60) as response:
            return json.load(response)

    start = time.monotonic()
    opened = request("api/assets", {"files": [str(p) for p in paths]})
    tracks = opened["items"]
    key = request("api/studio/prepare", {"tracks": tracks, "interruptible": True, "reuseJson": True,
                                         "separateVocals": not mix_only, "engine": engine})["jobId"]
    status_path = f"api/status/{key}"
    stage_times = {}
    peak = 0
    try:
        while True:
            status = request(status_path)
            peak = max(peak, memory_bytes(worker.pid))
            mark = time.monotonic() - start
            stage = (status["itemIndex"], status["stage"])
            if stage not in stage_times:
                stage_times[stage] = round(mark, 3)
                print(f"{mark:.2f} {status['current']} {status['stage']}", file=sys.stderr, flush=True)
            if status["status"] != "running":
                break
            time.sleep(0.5)
        results = []
        for index, row in enumerate(status["review"]):
            entry = {"summary": row, "stagesAtSeconds": {stage: t for (i, stage), t in stage_times.items() if i == index}}
            if row["state"] == "ready":
                track = request(f"api/studio/{key}/{index}/track")
                entry.update(words=len(track["words"]), occurrences=dict(Counter(w.get("kind") for w in track["words"])),
                             presentation=dict(Counter(w.get("presentation") for w in track["words"])),
                             editable=track["canEditWords"], generated=track["generatedTimeline"],
                             hasStem=bool(track.get("vocalSource")), acousticReport=track.get("analysisReport"))
            results.append(entry)
        return {"elapsedSeconds": time.monotonic() - start, "peakProcessTreeRSSBytes": peak,
                "status": status["status"], "cases": results, "log": status["log"]}
    except BaseException:
        request("api/studio/cancel", {"jobId": key})
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--engine", default="auto")
    parser.add_argument("--mix-only", action="store_true")
    parser.add_argument("audio", nargs="+", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="protoke-workflow-") as directory:
        ready = Path(directory) / "ready.json"
        backend = Path(__file__).resolve().parents[1] / "app.py"
        worker = subprocess.Popen([sys.executable, "-B", backend, "--native-service", ready],
                                  env={**os.environ, "PROTOKE_PHONETIC_CLI": str(args.binary.resolve())},
                                  stdin=subprocess.PIPE, stdout=sys.stderr, stderr=sys.stderr)
        try:
            deadline = time.monotonic() + 15
            while not ready.is_file():
                if worker.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("The studio service could not start.")
                time.sleep(0.05)
            print(json.dumps(run(json.loads(ready.read_bytes()), worker, [a.resolve() for a in args.audio],
                                 args.mix_only, args.engine), indent=2))
        finally:
            worker.stdin.close()
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                worker.terminate()
                worker.wait()


if __name__ == "__main__":
    main()
