"""A test-only guard for Python sockets and DNS. Local IPC stays available."""
import ipaddress
import os
from pathlib import Path
import socket
import sys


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
    elif event in ("socket.getaddrinfo", "socket.gethostbyname", "socket.gethostbyaddr"):
        require_loopback(args[0])


sys.addaudithook(audit)

# macOS Foundation can pick its per-user temporary directory despite TMPDIR.
# Report the path passed by the actual frontend to this specific test process.
if (pointer := os.environ.get("PROTOKE_CI_READY_POINTER")) and "--native-service" in sys.argv:
    marker = Path(pointer)
    temporary = marker.with_suffix(".tmp")
    temporary.write_text(sys.argv[sys.argv.index("--native-service") + 1], encoding="utf-8")
    temporary.replace(marker)
