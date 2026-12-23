"""Ask `protoke studio --serve` for several things at once, as the Windows window does.

    python scripts/serve_check.py PROTOKE_TOOL
"""
import json
import subprocess
import sys

process = subprocess.Popen([sys.argv[1], "studio", "--serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8")
paths = {1: "api/defaults", 2: "api/face/presets", 3: "api/studio/component-status", 4: "api/nothing", 5: "api/status/absent"}
for number, path in paths.items():
    process.stdin.write(json.dumps({"id": number, "path": path}) + "\r\n")
process.stdin.write(json.dumps({"id": 6, "media": ["absent", 0, "audio"]}) + "\n")
process.stdin.flush()
rows = {}
while len(rows) < 6:
    row = json.loads(process.stdout.readline())
    rows[row["id"]] = row
process.stdin.write("not JSON\n" + json.dumps({"path": "api/face/presets"}) + "\n")
process.stdin.flush()
assert json.loads(process.stdout.readline())["code"] == 1
assert json.loads(process.stdout.readline())["answer"] == rows[2]["answer"]
assert [rows[n]["code"] for n in (1, 2, 3)] == [0, 0, 0], rows
assert rows[4]["code"] and rows[5]["code"] and rows[6] == {"id": 6, "code": 0, "answer": None}, (rows[4], rows[5], rows[6])


def ask(path, body):
    process.stdin.write(json.dumps({"id": 7, "path": path, "body": body}) + "\n")
    process.stdin.flush()
    return json.loads(process.stdout.readline())


# What the Windows window leaves to the shared code.
rules = ask("window/rules", {})["answer"]
assert rules["palettes"] and rules["status"]["ready"] and "compositionMode" in rules["redirect"], rules
painted = ask("window/palette", {"settings": rows[1]["answer"], "name": rules["palettes"][0]})["answer"]
assert painted["settings"]["accent"].startswith("#") and len(painted["equaliser"]) == 5, painted
assert ask("window/director-profile", {"settings": {}, "name": "gentle"})["answer"]["directorAesthetic"] == "lovely"
assert ask("window/open", {"paths": []})["code"]
assert ask("window/nothing", {})["code"]
process.stdin.close()
assert process.wait(timeout=10) == 0
print("The session answers requests side by side and ends with its caller.")
