"""A test-only guard for Python sockets and DNS. Local IPC stays available."""
import faulthandler
import ipaddress
import os
from pathlib import Path
import socket
import sys
import threading


def require_loopback(host):
    if host in ("localhost", b"localhost", None):
        return
    try:
        if ipaddress.ip_address(host.decode() if isinstance(host, bytes) else host).is_loopback:
            return
    except (ValueError, UnicodeError):
        pass
    raise PermissionError("CI offline guard blocked a non-loopback connection")


def audit(event, args):
    if event == "socket.connect" and args[0].family in (socket.AF_INET, socket.AF_INET6):
        require_loopback(args[1][0])
    elif event == "socket.gethostbyaddr":
        raise PermissionError("CI offline guard blocked reverse DNS")
    elif event in ("socket.getaddrinfo", "socket.gethostbyname"):
        require_loopback(args[0])


sys.addaudithook(audit)

# macOS Foundation can pick its per-user temporary directory despite TMPDIR.
# Report the path passed by the actual frontend to this specific test process.
if "--native-service" in sys.argv:
    ready = Path(sys.argv[sys.argv.index("--native-service") + 1])

    def report_a_stuck_start():
        # Not dump_traceback_later: it reads the other threads while they run,
        # and on Windows the service stopped answering in the middle of that.
        if not ready.is_file():
            faulthandler.dump_traceback(all_threads=True)

    timer = threading.Timer(12, report_a_stuck_start)
    timer.daemon = True
    timer.start()
    if pointer := os.environ.get("PROTOKE_CI_READY_POINTER"):
        marker = Path(pointer)
        temporary = marker.with_suffix(".tmp")
        temporary.write_text(sys.argv[sys.argv.index("--native-service") + 1], encoding="utf-8")
        temporary.replace(marker)
