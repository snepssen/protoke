"""Ask the servers whether every pinned model file is still there, with its size and checksum.

    python scripts/model_addresses.py PROTOKE_TOOL

Only headers are read, nothing is downloaded. Run it before a release: a pin
can stop working without any change here, when its publisher rewrites a
repository. The bytes are what is pinned, so a file that moved gets another
`from:` in ModelCatalogue.swift (and in the Python module), not another pin.
"""
from concurrent.futures import ThreadPoolExecutor
import json
import subprocess
import sys
import urllib.error
import urllib.request


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def head(address, follow):
    opener = urllib.request.build_opener(*([] if follow else [Stay]))
    try:
        return opener.open(urllib.request.Request(address, method="HEAD", headers={"User-Agent": "protoke", "Accept-Encoding": "identity"}), timeout=40)
    except urllib.error.HTTPError as answer:
        return answer


def check(model, file):
    first, last = head(file["address"], False), head(file["address"], True)
    size = first.headers.get("X-Linked-Size") or last.headers.get("Content-Length")
    # Hugging Face names the SHA-256 of its large files, and only of those.
    named = (first.headers.get("X-Linked-ETag") or "").strip('"')
    problem = (f"answered {last.status}" if last.status != 200
               else f"has {size} bytes, not {file['size']}" if size and int(size) != file["size"]
               else "has another checksum" if len(named) == 64 and named != file["sha256"] else None)
    known = "size and checksum" if len(named) == 64 else "size" if size else "address only"
    return problem, f"{'FAIL' if problem else 'ok  '} {model['id']}: {file['name']}: {problem or known}"


def main():
    listed = json.loads(subprocess.check_output([sys.argv[1], "models", "list"]))["models"]
    with ThreadPoolExecutor(6) as pool:
        rows = list(pool.map(lambda pair: check(*pair), [(model, file) for model in listed for file in model["files"]]))
    print("\n".join(line for _, line in rows))
    return any(problem for problem, _ in rows)


if __name__ == "__main__":
    sys.exit(main())
