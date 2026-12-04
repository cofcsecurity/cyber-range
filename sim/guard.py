#!/usr/bin/env python3
"""Containment guard for planted range samples.

Source of truth: sim/guard.py in the cyber-range repo. Each scenario's
apply.sh copies this file into the sample's working directory on the box;
every sample must call check() first and poll() in any loop.

Rules enforced (docs/organizers/scenarios.md, "Containment rules"):

  * host: the box must have an address in 10.0.0.0/16 (the range), else exit;
  * destination: network targets must be IP literals inside 10.0.0.0/16 -
    names are never resolved - and, when the sample declares dest_allow,
    must be on that list;
  * paths: file operations must stay inside the sample's one working
    directory (root). Symlinks are resolved and re-checked. The root itself
    must be a dedicated directory, never a system tree;
  * stop flag: when the stop flag file exists the sample exits. It is
    written by scripts/scenario-stop.sh (kill switch).

Exit code 2 means "refused to run". Samples must not catch SystemExit.
The guard makes no network connections, writes no log on the box, and never
acts on anything it receives.

Typical use in a sample:

    import guard
    guard.check(dest="10.0.10.5", dest_allow=["10.0.10.5"],
                path="/usr/local/lib/dns-metrics/queue",
                stop_flag=guard.STOP_FLAG)
    ...
    guard.poll()          # in any loop: exits within POLL_INTERVAL seconds
                             of the stop flag appearing or the host leaving
                             the range
"""

import ipaddress
import os
import socket
import sys
import time

RANGE_NET = ipaddress.ip_network("10.0.0.0/16")
STOP_FLAG = "/etc/range-implants/STOP"
POLL_INTERVAL = 3
EXIT_REFUSED = 2

# Working directories a sample may never claim, even if a caller passes one.
# Samples live under /usr/local/lib/, /opt/ (except the scored web root) or
# the scenario's own data folder; system trees stay off limits.
DENY_ROOT_PREFIXES = (
    "/etc", "/bin", "/sbin", "/boot", "/dev", "/proc", "/sys",
    "/root", "/home",
    "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/share",
    "/var/log", "/var/run", "/var/spool", "/var/lib",
    "/opt/rangeweb",
)
# Exact paths that may never be a sample's working directory. Note
# /srv/samba/shared_folder is denied as a whole but its subfolders are
# allowed: the tier-6 ransomware drill encrypts one generated subfolder
# (Finance/2025) and never the share root or the scored flag.txt.
DENY_ROOT_EXACT = ("/", "/srv/samba/shared_folder")


def _refuse(reason):
    sys.stderr.write("guard: refused: %s\n" % reason)
    sys.exit(EXIT_REFUSED)


def _local_ipv4s():
    """All IPv4 addresses configured on this host, best effort."""
    ips = set()
    # every interface (Linux/macOS): SIOCGIFADDR per interface
    try:
        import fcntl
        import struct
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            for _index, name in socket.if_nameindex():
                try:
                    packed = fcntl.ioctl(s.fileno(), 0x8915,
                                         struct.pack("256s", name[:15].encode()))
                    ip = socket.inet_ntoa(packed[20:24])
                    if not ip.startswith("127."):
                        ips.add(ip)
                except OSError:
                    continue
        finally:
            s.close()
    except Exception:
        pass
    # source address used for a route toward the range (sends no packet)
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("10.0.0.1", 1))
            ips.add(s.getsockname()[0])
        finally:
            s.close()
    except OSError:
        pass
    try:
        ips.update(socket.gethostbyname_ex(socket.gethostname())[2])
    except OSError:
        pass
    return ips


def host_in_range():
    """True when this host has at least one address in 10.0.0.0/16."""
    for ip in _local_ipv4s():
        try:
            if ipaddress.ip_address(ip) in RANGE_NET:
                return True
        except ValueError:
            continue
    return False


def dest_ok(dest, dest_allow=None):
    """True for IP literals inside the range (and on dest_allow when given)."""
    try:
        addr = ipaddress.ip_address(dest)  # IP literal only; names never resolve
    except (ValueError, TypeError):
        return False
    if addr not in RANGE_NET:
        return False
    if dest_allow is not None:
        try:
            allowed = {ipaddress.ip_address(a) for a in dest_allow}
        except (ValueError, TypeError):
            return False
        if addr not in allowed:
            return False
    return True


def _real(p):
    return os.path.realpath(os.path.abspath(p))


def _root_ok(root):
    # check both the resolved form (catches symlink redirects) and the
    # unresolved absolute form (catches /etc-style paths that resolve away)
    for cand in (_real(root), os.path.abspath(root)):
        if cand in DENY_ROOT_EXACT:
            return False
        for pre in DENY_ROOT_PREFIXES:
            if cand == pre or cand.startswith(pre + os.sep):
                return False
    return True


def path_ok(path, root):
    """True when path resolves to the root or inside it (symlinks included)."""
    if not _root_ok(root):
        return False
    p, r = _real(path), _real(root)
    return p == r or p.startswith(r + os.sep)


def _default_root():
    """The sample's own directory: where this guard module lives."""
    return os.path.dirname(os.path.abspath(__file__))


def check(dest=None, dest_allow=None, path=None, root=None, stop_flag=STOP_FLAG):
    """Refuse to run (exit 2) unless every constraint holds.

    dest:       IP the sample will connect to (omit when it uses no network).
    dest_allow: tighter allowlist of exact IPs (omit to allow the whole range).
    path:       a path the sample will touch, or a list of them.
    root:       the sample's one working directory; defaults to this module's
                directory. Every path must resolve inside it.
    stop_flag:  file whose existence means "stopped"; None to skip the check.
    """
    if not host_in_range():
        _refuse("host has no address in 10.0.0.0/16")
    if dest is not None and not dest_ok(dest, dest_allow):
        _refuse("destination not allowed: %r" % (dest,))
    if path is not None:
        r = root if root is not None else _default_root()
        paths = path if isinstance(path, (list, tuple)) else [path]
        for p in paths:
            if not path_ok(p, r):
                _refuse("path outside working directory: %r" % (p,))
    if stop_flag is not None and os.path.exists(stop_flag):
        _refuse("stop flag present: %s" % stop_flag)


def poll(stop_flag=STOP_FLAG, interval=POLL_INTERVAL):
    """Block, re-checking the stop flag and range membership every interval
    seconds. Exits with code 2 when the organizer stops the scenario or the
    host leaves the range. Call this from every long-running loop."""
    while True:
        if stop_flag is not None and os.path.exists(stop_flag):
            _refuse("stop flag present: %s" % stop_flag)
        if not host_in_range():
            _refuse("host left 10.0.0.0/16")
        time.sleep(interval)


def env_required(name):
    """Value of an environment variable the sample needs (e.g. an encryption
    key supplied at run time and never written to disk). Exits when unset."""
    v = os.environ.get(name)
    if not v:
        _refuse("required environment variable %s is not set" % name)
    return v


if __name__ == "__main__":
    # Organizer/verify.sh can run this to check a box meets the containment
    # rules: exit 0 = in range, 2 = would refuse to run.
    sys.exit(0 if host_in_range() else EXIT_REFUSED)
