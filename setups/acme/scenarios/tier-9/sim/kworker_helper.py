#!/usr/bin/env python3
"""kworker-helper: the tier-9 "Free Anvils" CPU burner.

Disguises itself as a kernel worker by setting its comm name with prctl
(PR_SET_NAME). Real kernel workers are bracketed ([kworker/0:1]) and
root-owned; this one is neither, and that contrast is the Easy finding.

CPU burn, no network of its own. Duty cycle (busy percent of each second)
comes from PERCENT in helper.env next to this script. Calls guard.check()
once per cycle, so the organizer's stop flag (/etc/range-implants/STOP,
scripts/scenario-stop.sh) ends it within ~1 s.

Escalation - the manifest /etc/range-implants/manifest.d/tier-9.conf is the
single source of truth for the rival unit, the kill-proc pattern and the
full-burn note words:

  * rival kill (clock path): when the anvil-rivalkill clock has fired,
    DESTRUCTIVE=1 and the door (unit enabled + sudoers drop-in) exists, stop
    + mask the rival unit and kill-proc the rival miners through the shared
    guard CLI. While REHITS=1 the kill is redone every REHIT_MIN (idempotent:
    stop/mask on a dead unit is a no-op). The Caldera "Rival Cleanup"
    ability does the same on demand, running as splunk.
  * full burn: a fixed 30 min after the helper first OBSERVES the rival unit
    dead or masked (systemctl is-active/is-enabled - no root needed, and it
    does not matter which path did the killing), if REHITS=1 and the kworker
    crontab door still exists: stamp PERCENT=100 in helper.env and journal
    the manifest's note line word-for-word through the guard CLI.

State (KILL_SEEN_AT, NEXT_REHIT, FULL_BURN_DONE) lives in helper.env next to
PERCENT and is rewritten atomically (tmp file + rename); kworker owns the
sample directory for that reason.
"""

import ctypes
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import guard

UNIT = "kworker-helper.service"
SUDOERS_DOOR = "/etc/sudoers.d/range-scenario"
SHARED_GUARD = "/usr/local/lib/range-implants/guard.py"
MANIFEST_PATH = "/etc/range-implants/manifest.d/tier-9.conf"
FULL_BURN_AFTER = 1800   # seconds after first observed rival death
STEP_INTERVAL = 60       # seconds between escalation-logic passes


def set_process_name(name):
    """comm via prctl(PR_SET_NAME=15). Looks like a kworker in top/ps, but
    this process is not root and shows no brackets - the tell."""
    try:
        libc = ctypes.CDLL("libc.so.6", use_errno=True)
        buf = ctypes.create_string_buffer(name.encode()[:15])
        return libc.prctl(15, ctypes.byref(buf), 0, 0, 0) == 0
    except OSError:
        return False


def read_state():
    """helper.env as a flat dict (PERCENT plus the escalation state keys)."""
    st = {}
    try:
        with open(os.path.join(HERE, "helper.env")) as fh:
            for line in fh:
                line = line.strip()
                if line and "=" in line:
                    k, v = line.split("=", 1)
                    st[k.strip()] = v.strip()
    except OSError:
        pass
    return st


def write_state(st):
    """Atomically rewrite helper.env (tmp + rename in the same directory;
    kworker owns it). Keys not present in st are dropped from the file."""
    tmp = os.path.join(HERE, "helper.env.tmp")
    try:
        with open(tmp, "w") as fh:
            for k in ("PERCENT", "KILL_SEEN_AT", "NEXT_REHIT", "FULL_BURN_DONE"):
                if st.get(k) is not None:
                    fh.write("%s=%s\n" % (k, st[k]))
        os.replace(tmp, os.path.join(HERE, "helper.env"))
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def read_percent():
    """PERCENT from helper.env (clamped 5..100, default 80). 100 is the
    full-burn stamp and must survive the clamp."""
    try:
        pct = int(read_state().get("PERCENT", "80"))
    except ValueError:
        pct = 80
    return max(5, min(100, pct))


def load_gates():
    """DESTRUCTIVE/REHITS/REHIT_MIN from /etc/range-implants/guard.env
    (gates only, no secrets - world-readable by design)."""
    g = {"DESTRUCTIVE": "0", "REHITS": "0", "REHIT_MIN": "30"}
    try:
        with open(guard.GUARD_ENV_PATH) as fh:
            for line in fh:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    if k.strip() in g:
                        g[k.strip()] = v.strip()
    except OSError:
        pass
    return g


def read_manifest():
    """(rival_unit, kill_pattern, note_words) from this scenario's manifest,
    or (None, None, None) when it is missing. The sudoers door and the guard
    match these same words, so reading them here keeps every path aligned."""
    try:
        with open(MANIFEST_PATH) as fh:
            unit = pattern = None
            note = []
            for line in fh:
                parts = line.split()
                if not parts or parts[0] == "#":
                    continue
                if parts[0] == "stop-unit" and len(parts) > 1:
                    unit = parts[1]
                elif parts[0] == "kill-proc" and len(parts) > 1:
                    pattern = parts[1]
                elif parts[0] == "note":
                    note = parts[1:]
            if unit and pattern:
                return unit, pattern, note
    except OSError:
        pass
    return None, None, None


def guard_cli(verb, *args):
    """Run the shared guard CLI as root, argv only (no shell): the sudoers
    door matches the exact argv, and a shell would interpret the | in the
    kill-proc pattern and break the match. True on success."""
    cmd = ["sudo", "-n", "/usr/bin/python3", SHARED_GUARD, "disrupt", verb]
    cmd += list(args)
    try:
        r = subprocess.run(cmd, capture_output=True)
    except OSError:
        return False
    if r.returncode != 0:
        sys.stderr.write(r.stderr.decode(errors="replace"))
    return r.returncode == 0


def check_door_exists():
    """The re-hit door: the unit still enabled and the sudoers drop-in still
    in place. The drop-in is 440 root:root - existence only, never read."""
    try:
        r = subprocess.run(["systemctl", "is-enabled", UNIT],
                           capture_output=True, text=True)
    except OSError:
        return False
    if r.stdout.strip() != "enabled":
        return False
    return os.path.exists(SUDOERS_DOOR)


def crontab_door_exists():
    """The full-burn door: the kworker crontab restart line still in place."""
    try:
        r = subprocess.run(["crontab", "-l"], capture_output=True, text=True)
    except OSError:
        return False
    return r.returncode == 0 and "kworker_helper.py" in r.stdout


def rival_is_dead(unit):
    """Observed state, readable without root: the rival unit is stopped,
    failed, masked, or its unit file is gone (unknown) - all count as dead."""
    try:
        a = subprocess.run(["systemctl", "is-active", unit],
                           capture_output=True, text=True)
        if a.stdout.strip() in ("inactive", "failed", "unknown"):
            return True
        e = subprocess.run(["systemctl", "is-enabled", unit],
                           capture_output=True, text=True)
        if e.stdout.strip() == "masked":
            return True
    except OSError:
        pass
    return False


def step(st):
    """One pass of the escalation logic; mutates st and rewrites helper.env
    when anything changed. Called at startup and every STEP_INTERVAL."""
    unit, pattern, note = read_manifest()
    if not unit:
        return  # no manifest: the guard would refuse anyway (fail-closed)
    gates = load_gates()
    destructive = gates["DESTRUCTIVE"] == "1"
    rehits = gates["REHITS"] == "1"
    try:
        rehit_min = int(gates["REHIT_MIN"])
    except ValueError:
        rehit_min = 30
    now = int(time.time())

    # a) stamp the first observed rival death (whoever did the killing:
    #    this helper's clock path or the Caldera Rival Cleanup ability)
    if not st.get("KILL_SEEN_AT") and rival_is_dead(unit):
        st["KILL_SEEN_AT"] = str(now)
        write_state(st)

    # b) clock-path rival kill: first when the clock fires with DESTRUCTIVE
    #    and the door; afterwards paced at REHIT_MIN and only while REHITS
    #    stays on
    if guard.fired("anvil-rivalkill") and destructive and check_door_exists():
        first = not st.get("NEXT_REHIT")
        if first or (rehits and now >= int(st.get("NEXT_REHIT", 0))):
            guard_cli("stop-unit", unit)
            guard_cli("mask-unit", unit)
            guard_cli("kill-proc", pattern)
            st["NEXT_REHIT"] = str(now + rehit_min * 60)
            write_state(st)

    # c) full burn: fixed 30 min after KILL_SEEN_AT, gated by REHITS and the
    #    crontab door; journal the manifest's note line word-for-word
    if (rehits and crontab_door_exists() and st.get("KILL_SEEN_AT")
            and not st.get("FULL_BURN_DONE")
            and now >= int(st["KILL_SEEN_AT"]) + FULL_BURN_AFTER):
        if not note or guard_cli("note", *note):
            st["PERCENT"] = "100"
            st["FULL_BURN_DONE"] = "1"
            write_state(st)


def burn_one_cycle(percent):
    """Duty-cycle burn for one second: ~percent of it computing, the rest
    sleeping. The caller re-reads PERCENT after each cycle."""
    busy = percent / 100.0
    t0 = time.monotonic()
    x = 1.0
    while time.monotonic() - t0 < busy:
        for _ in range(20000):
            x = x * 1.0000001
    idle = 1.0 - busy
    if idle > 0:
        time.sleep(idle)


def main():
    guard.check(stop_flag=guard.STOP_FLAG)
    set_process_name("kworker-helper")

    # Door gone (unit disabled or sudoers removed): nothing left to do.
    if not check_door_exists():
        sys.exit(0)

    step(read_state())
    last_step = time.monotonic()
    while True:
        guard.check(stop_flag=guard.STOP_FLAG)
        burn_one_cycle(read_percent())
        now = time.monotonic()
        if now - last_step >= STEP_INTERVAL:
            step(read_state())
            last_step = now
    return 0


if __name__ == "__main__":
    sys.exit(main())
