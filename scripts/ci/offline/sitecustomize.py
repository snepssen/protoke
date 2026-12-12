"""A test-only guard for Python sockets and DNS. Local IPC stays available."""
import ipaddress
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
