#!/usr/bin/env python3
"""Containment guard for planted range samples.

Source of truth: sim/guard.py in the cyber-range repo. Each scenario's
apply.sh copies this file into the sample's working directory on the box;
every sample must call check() first and poll() in any loop.

This is the guard v2 manifest mode. It enforces:

  * host: the box must have an address in 10.0.0.0/16 (the range), else exit;
  * destination: network targets must be IP literals inside 10.0.0.0/16 -
    names are never resolved - and, when the sample declares dest_allow,
    must be on that list;
  * paths: file operations must stay inside the sample's one working
    directory (root). Symlinks are resolved and re-checked. The root itself
    must be a dedicated directory, never a system tree;
  * stop flag: when the stop flag file exists the sample exits. It is
    written by scripts/scenario-stop.sh (kill switch);
  * manifest mode: destructive actions require guard.env and a matching
    manifest entry; journal entries are written before acting;
  * lifeline protection: ssh units, root, and lifeline users (ubuntu, ec2-user,
    admin) are protected from destructive actions;
  * clock: a single network call to http://10.0.30.20:8899/clock/<name> to
    read a Unix epoch value.

Exit code 2 means "refused to run". Samples must not catch SystemExit.
The guard makes ONE network connection (to read the clock); it writes only
to the journal file when acting.

Typical use in a sample (basic containment):

    import guard
    guard.check(dest="10.0.10.5", dest_allow=["10.0.10.5"],
                path="/usr/local/lib/dns-metrics/queue",
                stop_flag=guard.STOP_FLAG)
    ...
    guard.poll()          # in any loop: exits within POLL_INTERVAL seconds
                             of the stop flag appearing or the host leaving
                             the range

Typical use for manifest mode (privileged destructive actions):

    import guard
    # Authorize and journal a service stop
    guard.disrupt("stop-unit", "rangeweb.service")
    # Check lateral movement
    guard.lateral_ok("10.0.10.20", "splunk")
    # Read the clock
    t = guard.clock("rre-fire")

CLI usage (run via sudo by samples):

    python3 guard.py disrupt <verb> [args...]   # authorize + journal + act
    python3 guard.py lateral-ok <dest-ip> <user>  # check lateral access
    python3 guard.py clock <name>               # read clock value

"""

import argparse
import base64
import ipaddress
import os
import random
import socket
import string
import subprocess
import sys
import time

RANGE_NET = ipaddress.ip_network("10.0.0.0/16")
# Blue teams 11 and up live in 10.16.0.0/12 (scripts/addrplan.py, docs/scale-plan.md). That space is NOT in the range by default: it counts
# only when a root-owned marker file on this box lists the /16 blocks the build really added to the VPC (provision-range.sh writes it for
# teams past 10), and only blocks inside the blue supernet and no wider than a /16 are believed. No marker, or any problem with it: the
# range is 10.0.0.0/16 and nothing else, exactly as before.
BLUE_SUPERNET = ipaddress.ip_network("10.16.0.0/12")
SUPERNET_MARKER = "/etc/range-implants/blue-supernet"
_MARKER_OWNER_UID = 0
STOP_FLAG = "/etc/range-implants/STOP"
POLL_INTERVAL = 3
EXIT_REFUSED = 2
EXIT_CLOCK_UNREACHABLE = 1
EXIT_NO_CONFIG = 2

# Default lifeline users (can be overridden in guard.env). `gold` is the
# out-of-band management/recovery account (same name on every box); the others
# are the AMI provisioning defaults. None may be locked out by a hit.
LIFELINE_USERS_DEFAULT = ["ubuntu", "ec2-user", "admin", "gold"]

# Protected SSH units
SSH_UNIT_PATTERNS = ["ssh", "sshd", "sshd.socket", "sshd.service"]

# Hard-coded protected IPs (white net, never lateral targets)
PROTECTED_IPS = ["10.0.20.10", "10.0.30.20"]  # scoring box, caldera

# SPREAD (guard.env, plan decision 5): how far red may spread in one
# operation, enforced by the lateral-ok verb.
#   hop             one allowlisted hop: the destination must be in
#                   LATERAL_ALLOW (the default, and what a hop-only build gets)
#   chain           chained hops: any destination inside the range
#   hop-then-chain  hop until SPREAD_CHAIN_AT_MIN minutes after T0 (the
#                   event-start clock), then chain. No T0 clock = hop only.
SPREAD_DEFAULT = "hop"
SPREAD_CHAIN_AT_MIN_DEFAULT = 180

# Guard config paths
GUARD_ENV_PATH = "/etc/range-implants/guard.env"
MANIFEST_DIR = "/etc/range-implants/manifest.d"
JOURNAL_PATH = "/var/lib/range-implants/journal"

# The shared guard install (spec 1.1). Scenario sudoers doors grant the CLI
# only at this path, so non-root disrupt() re-execs the shared copy, not the
# per-sample one that imported us.
SHARED_GUARD = "/usr/local/lib/range-implants/guard.py"

# Clock endpoint (single network connection the guard ever makes)
CLOCK_HOST = "10.0.30.20"
CLOCK_PORT = 8899
CLOCK_TIMEOUT = 3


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


def _extra_nets():
    """The blue /16 blocks this build added, from the marker file; () for no marker or a marker that is not trustworthy."""
    try:
        st = os.stat(SUPERNET_MARKER)
        if st.st_uid != _MARKER_OWNER_UID or st.st_mode & 0o022 or not os.path.isfile(SUPERNET_MARKER):
            return ()
        nets = []
        for line in open(SUPERNET_MARKER).read().split():
            n = ipaddress.ip_network(line, strict=True)
            if n.version != 4 or not n.subnet_of(BLUE_SUPERNET) or n.prefixlen < 16:
                return ()                      # one bad entry and the whole file is ignored
            nets.append(n)
        return tuple(nets)
    except (OSError, ValueError):
        return ()


def range_nets():
    """Every network that counts as the range on this box: 10.0.0.0/16 plus the marker's blue blocks, if any."""
    return (RANGE_NET,) + _extra_nets()


def _in_range(addr):
    return any(addr in n for n in range_nets())


def host_in_range():
    """True when this host has at least one address in the range."""
    for ip in _local_ipv4s():
        try:
            if _in_range(ipaddress.ip_address(ip)):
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
    if not _in_range(addr):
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
        if cand == "/" or cand.startswith("/etc") or cand.startswith("/bin") or \
           cand.startswith("/sbin") or cand.startswith("/boot") or cand.startswith("/dev") or \
           cand.startswith("/proc") or cand.startswith("/sys") or \
           cand.startswith("/root") or cand.startswith("/home") or \
           cand.startswith("/usr/bin") or cand.startswith("/usr/sbin") or \
           cand.startswith("/usr/lib") or cand.startswith("/usr/share") or \
           cand.startswith("/var/log") or cand.startswith("/var/run") or \
           cand.startswith("/var/spool") or cand.startswith("/var/lib") or \
           cand.startswith("/opt/rangeweb"):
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


def _load_guard_env():
    """Load guard.env into a dict. Returns None if file missing or unreadable."""
    env = {}
    try:
        if not os.path.isfile(GUARD_ENV_PATH):
            return None
        with open(GUARD_ENV_PATH, "r") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#"):
                    continue
                if "=" in line:
                    key, val = line.split("=", 1)
                    key = key.strip()
                    val = val.strip()
                    env[key] = val
    except Exception:
        return None
    return env


def _load_manifest():
    """Load all manifest .conf files. Returns list of (verb, args...) tuples or None on error."""
    entries = []
    try:
        if not os.path.isdir(MANIFEST_DIR):
            return None
        for fname in sorted(os.listdir(MANIFEST_DIR)):
            if not fname.endswith(".conf"):
                continue
            fpath = os.path.join(MANIFEST_DIR, fname)
            try:
                with open(fpath, "r") as f:
                    for line in f:
                        line = line.strip()
                        if not line or line.startswith("#"):
                            continue
                        parts = line.split(None)
                        if parts:
                            entries.append(tuple(parts))
            except Exception as e:
                sys.stderr.write("guard: warning: skipping manifest %s: %s\n" % (fpath, e))
                continue
    except Exception:
        return None
    return entries


def _lifeline_users(env):
    """Get lifeline users from env or defaults."""
    if env and "LIFELINE_USERS" in env:
        return [u.strip() for u in env["LIFELINE_USERS"].split(",") if u.strip()]
    return LIFELINE_USERS_DEFAULT.copy()


def _lateral_allow(env):
    """Get lateral allow CIDRs from env or defaults."""
    default = ["10.0.10.0/24"]
    if env and "LATERAL_ALLOW" in env:
        return [c.strip() for c in env["LATERAL_ALLOW"].split(",") if c.strip()]
    return default


def _spread_mode(env):
    """SPREAD value from env or the default (hop)."""
    if env and env.get("SPREAD"):
        return env["SPREAD"].strip()
    return SPREAD_DEFAULT


def _spread_chain_open(env):
    """True when a hop-then-chain build has reached its chain time.

    The chain window opens SPREAD_CHAIN_AT_MIN minutes after T0, read from
    the event-start clock file on the Caldera box. A missing or disarmed
    clock never opens the window (fail toward hop)."""
    t0 = clock("event-start")
    if t0 is None or t0 == 9999999999:
        return False
    chain_at = SPREAD_CHAIN_AT_MIN_DEFAULT
    if env and env.get("SPREAD_CHAIN_AT_MIN"):
        try:
            chain_at = int(env["SPREAD_CHAIN_AT_MIN"])
        except ValueError:
            pass
    return int(time.time()) >= t0 + chain_at * 60


def _lifeline_refused(verb, args, env):
    """Check if action should be refused due to lifeline protection. Returns (refused, reason)."""
    users = _lifeline_users(env)
    verb_lower = verb.lower()

    if verb_lower in ("stop-unit", "mask-unit"):
        # Refuse ssh-related units
        unit = args[0] if args else ""
        for pat in SSH_UNIT_PATTERNS:
            if pat in unit.lower():
                return True, "lifeline: ssh unit refused"
        return False, ""

    if verb_lower in ("passwd", "deny-ssh", "terminate-user"):
        # Refuse lifeline users and root
        user = args[0] if args else ""
        if not user:
            return True, "lifeline: user argument required"
        if user == "root":
            return True, "lifeline: root user protected"
        if user in users:
            return True, "lifeline: lifeline user protected"
        return False, ""

    return False, ""


def _ip_in_networks(ip_str, networks):
    """Check if IP is in any of the networks (CIDR strings)."""
    try:
        addr = ipaddress.ip_address(ip_str)
        for net_str in networks:
            try:
                net = ipaddress.ip_network(net_str, strict=False)
                if addr in net:
                    return True
            except ValueError:
                continue
    except ValueError:
        pass
    return False


def _lateral_ok_check(dest_ip, user, env):
    """Check lateral movement authorization. Returns (ok, reason)."""
    dest = dest_ip
    try:
        dest_addr = ipaddress.ip_address(dest)
    except ValueError:
        return False, "destination is not a valid IP literal"

    if not _in_range(dest_addr):
        return False, "destination outside range"

    # Check protected IPs
    for pip in PROTECTED_IPS:
        if dest_addr == ipaddress.ip_address(pip):
            return False, "destination is protected (white-net box)"

    # SPREAD enforcement (plan decision 5): hop = one allowlisted hop,
    # chain = any destination in the range, hop-then-chain = hop until the
    # chain window opens at the event clock, then chain.
    mode = _spread_mode(env)
    if mode == "hop-then-chain":
        mode = "chain" if _spread_chain_open(env) else "hop"
    if mode != "chain":
        lateral_allow = _lateral_allow(env)
        if not _ip_in_networks(dest, lateral_allow):
            return False, "destination not in LATERAL_ALLOW (SPREAD=%s)" % _spread_mode(env)

    # Check user is not a lifeline user
    users = _lifeline_users(env)
    if user == "root" or user in users:
        return False, "user is a lifeline user"

    return True, ""


def _journal_path():
    """Return the journal path, or None if directory doesn't exist."""
    jdir = os.path.dirname(JOURNAL_PATH)
    if os.path.isdir(jdir):
        return JOURNAL_PATH
    return None


def _journal_append(entry):
    """Append a journal entry line. Returns True on success, False on failure."""
    jpath = _journal_path()
    if not jpath:
        return False
    try:
        with open(jpath, "a") as f:
            f.write(entry + "\n")
        return True
    except Exception:
        return False


def _journal_entry(verb, arg1="", arg2=""):
    """Create a sanitized journal entry line."""
    # Sanitize pipe and newline out of args
    def sanitize(s):
        return s.replace("|", "").replace("\n", "").replace("\r", "")
    return "%d|%s|%s|%s" % (int(time.time()), sanitize(verb), sanitize(arg1), sanitize(arg2))


def _manifest_match(entries, verb, args):
    """Check if (verb, args) exactly matches a manifest entry."""
    for manifest_verb, *manifest_args in entries:
        if manifest_verb.lower() == verb.lower() and tuple(manifest_args) == tuple(args):
            return True
    return False


def _needs_destructive(verb):
    """Check if verb requires DESTRUCTIVE=1."""
    destructive_verbs = [
        "stop-unit", "mask-unit", "move-file", "write-file",
        "encrypt-in-place", "kill-proc", "sql-update", "mongo-drop",
        "relay-flood", "append-file"
    ]
    return verb.lower() in destructive_verbs


def _needs_lockout(verb):
    """Check if verb requires LOCKOUT=1 (implies DESTRUCTIVE=1)."""
    lockout_verbs = ["passwd", "deny-ssh", "terminate-user", "fw-block"]
    return verb.lower() in lockout_verbs


def _disrupt_check(verb, args, env, entries):
    """Run full check chain for disrupt verb. Returns (authorized, reason)."""
    if env is None:
        return False, "guard.env missing (fail-closed)"
    if entries is None:
        return False, "manifest.d missing (fail-closed)"

    # Check gating
    if _needs_lockout(verb):
        if env.get("DESTRUCTIVE", "0") != "1":
            return False, "DESTRUCTIVE=1 required for this verb"
        if env.get("LOCKOUT", "0") != "1":
            return False, "LOCKOUT=1 required for this verb"
    elif _needs_destructive(verb):
        if env.get("DESTRUCTIVE", "0") != "1":
            return False, "DESTRUCTIVE=1 required for this verb"

    # Lifeline check
    refused, reason = _lifeline_refused(verb, args, env)
    if refused:
        return False, reason

    # Manifest exact match
    if not _manifest_match(entries, verb, args):
        return False, "verb+args not in manifest"

    return True, ""


def _disrupt(verb, *args):
    """Internal disrupt function: check and act. Returns True on success, False on refusal.
    
    Precondition checks per verb are run first. The journal line is built, then written.
    If the journal write fails, refuse (exit 2, stderr reason, NO action).
    If the action command returns nonzero, append a corrective note line and exit 2.
    """
    env = _load_guard_env()
    entries = _load_manifest()

    # Fail-closed: missing config
    if env is None:
        sys.stderr.write("guard: refused: guard.env missing (fail-closed)\n")
        return False
    if entries is None:
        sys.stderr.write("guard: refused: manifest.d missing (fail-closed)\n")
        return False

    # Check authorization
    authorized, reason = _disrupt_check(verb, args, env, entries)
    if not authorized:
        sys.stderr.write("guard: refused: %s\n" % reason)
        return False

    # Precondition checks per verb
    verb_lower = verb.lower()
    if verb_lower == "move-file":
        if len(args) >= 1:
            src = args[0]
            if not os.path.isfile(src):
                sys.stderr.write("guard: refused: move-file source does not exist: %s\n" % src)
                return False

    if verb_lower == "write-file":
        if len(args) >= 2:
            content_file = args[1]
            if not os.path.isfile(content_file):
                sys.stderr.write("guard: refused: write-file content file does not exist: %s\n" % content_file)
                return False

    if verb_lower in ("stop-unit", "mask-unit"):
        if len(args) >= 1:
            unit = args[0]
            try:
                subprocess.run(["systemctl", "cat", unit], capture_output=True, check=True)
            except subprocess.CalledProcessError:
                sys.stderr.write("guard: refused: unit not found or not valid: %s\n" % unit)
                return False

    if verb_lower == "passwd":
        if len(args) >= 1:
            user = args[0]
            old_hash = None
            try:
                with open("/etc/shadow", "r") as f:
                    for line in f:
                        if line.startswith(user + ":"):
                            parts = line.split(":")
                            if len(parts) > 1:
                                old_hash = parts[1]
                                break
            except Exception:
                pass
            if old_hash is None:
                sys.stderr.write("guard: refused: could not read old shadow hash for user: %s\n" % user)
                return False

    # Build journal line
    journal_line = None
    if verb_lower in ("stop-unit", "mask-unit"):
        unit = args[0] if args else ""
        journal_verb = "stopped" if verb_lower == "stop-unit" else "masked"
        journal_line = _journal_entry(journal_verb, unit, "")
    elif verb_lower == "move-file":
        if len(args) >= 2:
            src, dst = args[0], args[1]
            journal_line = _journal_entry("moved", src, dst)
    elif verb_lower == "write-file":
        if len(args) >= 2:
            target = args[0]
            # only if the target exists: there is no .rre backup to restore
            # when the write created the file (spec 1.2)
            if os.path.exists(target):
                journal_line = _journal_entry("moved", target, target + ".rre")
    # kill-proc journals after the action (below): pkill exit 1 means nothing
    # matched, so the note wording depends on the outcome
    elif verb_lower == "sql-update":
        journal_line = _journal_entry("note", "support_cases rows updated via gearhart grant", "")
    elif verb_lower == "mongo-drop":
        if args:
            dbcoll = args[0]
            journal_line = _journal_entry("note", "dropped %s; data was exfiltrated earlier" % dbcoll, "")
    elif verb_lower == "relay-flood":
        journal_line = _journal_entry("note", "relay flood sent to range mailbox", "")
    elif verb_lower == "encrypt-in-place":
        if args:
            path = args[0]
            journal_line = _journal_entry("note", "encrypted %s in place; decryptor kept by the sample" % path, "")
    elif verb_lower == "passwd":
        if args:
            user = args[0]
            # Read old hash from /etc/shadow
            old_hash = None
            try:
                with open("/etc/shadow", "r") as f:
                    for line in f:
                        if line.startswith(user + ":"):
                            parts = line.split(":")
                            if len(parts) > 1:
                                old_hash = parts[1]
                                break
            except Exception:
                pass
            # Journal old hash (base64) - refuse if cannot read
            if old_hash:
                journal_line = _journal_entry("passwd", user, base64.b64encode(old_hash.encode()).decode())
            else:
                sys.stderr.write("guard: refused: could not read old shadow hash for user: %s\n" % user)
                return False
    elif verb_lower == "deny-ssh":
        if args:
            user = args[0]
            journal_line = _journal_entry("denied-ssh", "/etc/ssh/sshd_config.d/50-range-lockout.conf", "")
    elif verb_lower == "terminate-user":
        if args:
            user = args[0]
            journal_line = _journal_entry("note", "terminated sessions of %s" % user, "")
    elif verb_lower == "fw-block":
        # Windows only; journal only
        if args:
            port = args[0]
            journal_line = _journal_entry("note", "firewall rule blocking inbound %s" % port, "")
    elif verb_lower == "note":
        if args:
            text = " ".join(args)
            journal_line = _journal_entry("note", text, "")
        else:
            journal_line = _journal_entry("note", "", "")

    # WRITE the journal line FIRST - if this fails, refuse (exit 2)
    if journal_line:
        if not _journal_append(journal_line):
            sys.stderr.write("guard: refused: could not write journal entry\n")
            return False

    # NOW act - if action fails, append corrective note and exit 2
    try:
        if verb_lower == "stop-unit":
            if args:
                unit = args[0]
                subprocess.run(["systemctl", "stop", unit], check=True)
        elif verb_lower == "mask-unit":
            if args:
                unit = args[0]
                subprocess.run(["systemctl", "mask", unit], check=True)
        elif verb_lower == "move-file":
            if len(args) >= 2:
                src, dst = args[0], args[1]
                subprocess.run(["mv", "-f", src, dst], check=True)
        elif verb_lower == "write-file":
            if len(args) >= 2:
                target = args[0]
                content_file = args[1]
                # Backup target if exists
                if os.path.exists(target):
                    subprocess.run(["cp", "-f", target, target + ".rre"], check=True)
                # Copy content_file to target
                subprocess.run(["cp", "-f", content_file, target], check=True)
        elif verb_lower == "append-file":
            if len(args) >= 2:
                target = args[0]
                content_file = args[1]
                # Read content from content_file and append to target
                with open(content_file, "r") as f:
                    content = f.read()
                with open(target, "a") as f:
                    f.write(content)
        elif verb_lower == "kill-proc":
            if args:
                pattern = args[0]
                # pkill exits 1 when nothing matched - the clean case;
                # only >1 is an error (bad pattern, no permission, ...)
                r = subprocess.run(["pkill", "-f", pattern])
                if r.returncode > 1:
                    raise subprocess.CalledProcessError(
                        r.returncode, "pkill -f %s" % pattern)
                # note after the act so the wording matches the outcome
                _journal_append(_journal_entry(
                    "note",
                    ("killed processes matching %s" if r.returncode == 0
                     else "no processes matched %s") % pattern, ""))
        elif verb_lower == "passwd":
            if args:
                user = args[0]
                # Set random password (never printed)
                rand_pw = "".join(random.choices(string.ascii_letters + string.digits, k=16))
                subprocess.run(["chpasswd"], input=("%s:%s\n" % (user, rand_pw)).encode(), check=True)
        elif verb_lower == "deny-ssh":
            if args:
                user = args[0]
                dropin = "/etc/ssh/sshd_config.d/50-range-lockout.conf"
                # Create with header if doesn't exist
                if not os.path.exists(dropin):
                    with open(dropin, "w") as f:
                        f.write("# range lockout drop-in\n")
                # Append DenyUsers line if not already present (full line comparison)
                line = "DenyUsers %s\n" % user
                already = False
                try:
                    with open(dropin, "r") as f:
                        already = line in f.readlines()
                except Exception:
                    pass
                if not already:
                    with open(dropin, "a") as f:
                        f.write(line)
                # Reload ssh with subprocess.run - two commands with fallback
                try:
                    subprocess.run(["systemctl", "reload", "ssh"], check=True)
                except subprocess.CalledProcessError:
                    try:
                        subprocess.run(["systemctl", "reload", "sshd"], check=True)
                    except subprocess.CalledProcessError:
                        pass
        elif verb_lower == "terminate-user":
            if args:
                user = args[0]
                # loginctl exits 1 with "No sessions for ..." - the clean
                # case when there is nothing to terminate; >1 is an error
                r = subprocess.run(["loginctl", "terminate-user", user])
                if r.returncode > 1:
                    raise subprocess.CalledProcessError(
                        r.returncode, "loginctl terminate-user %s" % user)
    except subprocess.CalledProcessError as e:
        # Action failed - append corrective note
        note_line = _journal_entry("note", "%s %s action failed" % (verb, " ".join(args)), "")
        _journal_append(note_line)
        sys.stderr.write("guard: action failed: %s\n" % e)
        return False

    return True


def disrupt(verb, *args):
    """Authorize and perform a disruptive action via the CLI, or act inline if euid==0.
    
    If running as root (euid==0), perform the action directly.
    Otherwise, re-exec sudo -n <shared guard.py> disrupt <verb> <args> and
    propagate the exit code. The re-exec uses the shared install (SHARED_GUARD)
    when present, because the sudoers doors grant the CLI only at that path.

    Returns True on success, False on refusal.
    """
    if os.geteuid() == 0:
        return _disrupt(verb, *args)
    guard_path = SHARED_GUARD if os.path.isfile(SHARED_GUARD) else os.path.abspath(__file__)
    cmd = ["sudo", "-n", "/usr/bin/python3", guard_path, "disrupt", verb] + list(args)
    result = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    if result.returncode != 0:
        sys.stderr.write(result.stderr.decode(errors="replace"))
    return result.returncode == 0


def lateral_ok(dest_ip, user):
    """Check lateral movement authorization. Returns True if allowed, False otherwise."""
    env = _load_guard_env()
    
    # Fail-closed: missing config
    if env is None:
        sys.stderr.write("guard: refused: guard.env missing (fail-closed)\n")
        return False

    ok, reason = _lateral_ok_check(dest_ip, user, env)
    if not ok:
        sys.stderr.write("guard: refused: %s\n" % reason)
        return False

    return True


def clock(name):
    """Read clock value from http://10.0.30.20:8899/clock/<name>. Returns int or None."""
    import http.client
    try:
        conn = http.client.HTTPConnection(CLOCK_HOST, CLOCK_PORT, timeout=CLOCK_TIMEOUT)
        try:
            conn.request("GET", "/clock/%s" % name)
            resp = conn.getresponse()
            if resp.status == 200:
                body = resp.read().decode().strip()
                try:
                    return int(body)
                except ValueError:
                    return None
            return None
        finally:
            conn.close()
    except Exception:
        return None


def fired(name):
    """True iff clock value is not None, != 9999999999, and now >= value."""
    val = clock(name)
    if val is None:
        return False
    if val == 9999999999:
        return False
    return int(time.time()) >= val


def rehit_deadline():
    """Return now + REHIT_MIN*60 for re-hit pacing."""
    env = _load_guard_env()
    rehit_min = 30  # default
    if env and "REHIT_MIN" in env:
        try:
            rehit_min = int(env["REHIT_MIN"])
        except ValueError:
            pass
    return int(time.time()) + rehit_min * 60


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Guard v2 CLI")
    subparsers = parser.add_subparsers(dest="mode", help="Mode")

    # disrupt mode
    disrupt_parser = subparsers.add_parser("disrupt", help="Disruptive action")
    disrupt_parser.add_argument("verb", help="Action verb")
    disrupt_parser.add_argument("args", nargs="*", help="Verb arguments")

    # lateral-ok mode
    lateral_parser = subparsers.add_parser("lateral-ok", help="Check lateral movement")
    lateral_parser.add_argument("dest_ip", help="Destination IP")
    lateral_parser.add_argument("user", help="Target user")

    # clock mode
    clock_parser = subparsers.add_parser("clock", help="Read clock value")
    clock_parser.add_argument("name", help="Clock name")

    args = parser.parse_args()

    if args.mode == "disrupt":
        # disrupt() re-execs via sudo -n when this runs as a non-root user
        # (e.g. the tier-6 lockout ability runs it as svc-backup), so the
        # sudoers door can grant the CLI to a non-root caller. As root it acts
        # inline. Samples that already sudo'd to root are unaffected.
        success = disrupt(args.verb, *args.args)
        sys.exit(0 if success else EXIT_REFUSED)

    elif args.mode == "lateral-ok":
        ok = lateral_ok(args.dest_ip, args.user)
        sys.exit(0 if ok else EXIT_REFUSED)

    elif args.mode == "clock":
        val = clock(args.name)
        if val is not None:
            print(val)
            sys.exit(0)
        else:
            sys.exit(EXIT_CLOCK_UNREACHABLE)

    else:
        parser.print_help()
        sys.exit(1)
