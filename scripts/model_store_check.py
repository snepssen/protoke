"""Exercise a built `protoke models` with real weights and no internet.

A server on this computer hands out the models already installed here, and
cuts, stalls and spoils answers on purpose. Everything is written to --work.

    python scripts/model_store_check.py TOOL --work DIR [--speech]
"""

import argparse
import http.server
import json
import os
import shutil
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("tool")
parser.add_argument("--work", type=Path, required=True)
parser.add_argument("--speech", action="store_true", help="also install the 2.5 GB MLX speech model")
args = parser.parse_args()

here = {row["id"]: row for row in json.loads(subprocess.check_output([args.tool, "models", "status"]))["models"]}
listed = {row["id"]: row for row in json.loads(subprocess.check_output([args.tool, "models", "list"]))["models"]}
faults, requests = [], []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        row = next(row for row in listed.values() if self.path.startswith(f"/{row['repository']}/resolve/{row['revision']}/"))
        path = Path(here[row["id"]]["folder"]) / self.path.split(row["revision"] + "/")[1]
        size, asked = path.stat().st_size, self.headers.get("Range")
        start = int(asked[6:-1]) if asked else 0
        requests.append((path.name, start))
        fault = faults.pop(0) if faults and size > 1_000_000 else None
        self.send_response(206 if asked else 200)
        self.send_header("Content-Length", str(size - start))
        if asked:
            self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")
        self.end_headers()
        with open(path, "rb") as source:
            source.seek(start)
            sent = 0
            try:
                while block := source.read(1 << 20):
                    if fault == "cut" and sent > size // 3:
                        return
                    if fault == "slow":
                        time.sleep(.02)
                    self.wfile.write(bytes(len(block)) if fault == "wrong" else block)
                    sent += len(block)
            except OSError:
                pass

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
shutil.rmtree(args.work, ignore_errors=True) if (args.work / "made-by-model-store-check").exists() else None
args.work.mkdir(parents=True, exist_ok=True)
(args.work / "made-by-model-store-check").touch()
environment = {**os.environ, "HF_ENDPOINT": f"http://127.0.0.1:{server.server_port}", "HF_HOME": str(args.work / "hf")}
for key in ("HF_HUB_CACHE", "PROTOKE_IPA_MODEL_DIR", "PROTOKE_MUSIC_MODEL_DIR"):
    environment.pop(key, None)


def models(action, *rest):
    done = subprocess.run([args.tool, "models", action, "--root", str(args.work / "models"), *rest], env=environment,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True)
    return done.returncode, json.loads(done.stdout)


def expect(name, condition):
    print("ok  " if condition else "FAIL", name, flush=True)
    results[name] = bool(condition)


results, partial = {}, lambda: models("status", "ipa")[1]["models"][0]["partial"]
expect("nothing installed", models("status", "ipa")[1]["models"][0]["state"] == "absent")

faults[:] = ["slow"]
held = subprocess.Popen([args.tool, "models", "install", "--root", str(args.work / "models"), "--attached", "ipa"], env=environment,
                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
while partial() < 20_000_000:
    time.sleep(.05)
code, answer = models("install", "ipa")
expect("a second installation is refused", code and "already working" in answer["error"])
held.stdin.close()
expect("it ends with its caller", held.wait(10) == 130)
first = partial()
faults[:] = ["slow"]
held = subprocess.Popen([args.tool, "models", "install", "--root", str(args.work / "models"), "ipa"], env=environment,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE)
while partial() < first + 20_000_000:
    time.sleep(.05)
held.send_signal(signal.SIGKILL)
held.wait()
second = partial()
expect("it continued where it was", requests[-1][1] == first)
faults[:], requests[:] = ["cut"], []
code, answer = models("install", "ipa")
expect("a killed and a cut download finish", code == 0 and answer["models"][0]["state"] == "ready" and answer["models"][0]["verified"])
expect("nothing was fetched twice", [start for _, start in requests][0] == second and len(requests) == 2)

weights = Path(answer["models"][0]["folder"]) / "onnx/model_quantized.onnx"
when = weights.stat().st_mtime_ns
with open(weights, "r+b") as file:
    file.seek(1000)
    file.write(b"spoiled")
os.utime(weights, ns=(when, when))
expect("a spoiled file is found", models("verify", "ipa")[1]["models"][0]["state"] == "damaged")
faults[:] = ["wrong"]
code, answer = models("install", "ipa")
expect("wrong bytes are refused", code and "checksum" in answer["error"])
expect("a repair works", models("install", "ipa")[1]["models"][0]["state"] == "ready")
code, answer = models("remove", "ipa")
expect("removal frees everything", answer["models"][0]["state"] == "absent" and not (args.work / "models/ipa").exists())

if args.speech:
    started = time.monotonic()
    code, answer = models("install", "parakeet-mlx")
    print(f"     speech model in {time.monotonic() - started:.1f} s")
    expect("the speech model installs", code == 0 and answer["models"][0]["state"] == "ready")
sys.exit(0 if all(results.values()) else 1)
