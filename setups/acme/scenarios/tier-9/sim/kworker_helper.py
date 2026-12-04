#!/usr/bin/env python3
"""kworker-helper: the tier-9 "Free Anvils" CPU burner.

Disguises itself as a kernel worker by setting its comm name with prctl
(PR_SET_NAME). Real kernel workers are bracketed ([kworker/0:1]) and
root-owned; this one is neither, and that contrast is the Easy finding.

Pure CPU burn: no network code, no file writes. Duty cycle (busy percent of
each second) comes from PERCENT in helper.env next to this script. Calls
guard.check() once per cycle, so the organizer's stop flag
(/etc/range-implants/STOP, scripts/scenario-stop.sh) ends it within ~1 s.
"""

import ctypes
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)          # apply.sh copies guard.py next to this file
import guard


def set_process_name(name):
    """comm via prctl(PR_SET_NAME=15). Looks like a kworker in top/ps, but
    this process is not root and shows no brackets - the tell."""
    try:
        libc = ctypes.CDLL("libc.so.6", use_errno=True)
        buf = ctypes.create_string_buffer(name.encode()[:15])
        return libc.prctl(15, ctypes.byref(buf), 0, 0, 0) == 0
    except OSError:
        return False


def read_percent():
    """PERCENT from helper.env next to this script (clamped 5..95, default 80).
    Read from the file, not the environment: cron starts this script directly,
    where no systemd EnvironmentFile exists."""
    pct = 80
    try:
        with open(os.path.join(HERE, "helper.env")) as fh:
            for line in fh:
                if line.startswith("PERCENT="):
                    pct = max(5, min(95, int(line.split("=", 1)[1].strip())))
    except (OSError, ValueError):
        pass
    return pct


def burn(percent):
    """Duty-cycle burn: ~percent of each second computing, the rest sleeping.
    guard.check() exits (code 2) when the stop flag appears or the host leaves
    the range; it never returns otherwise."""
    busy = percent / 100.0
    while True:
        guard.check(stop_flag=guard.STOP_FLAG)
        t0 = time.monotonic()
        x = 1.0
        while time.monotonic() - t0 < busy:
            for _ in range(20000):
                x = x * 1.0000001
        idle = 1.0 - busy
        if idle > 0:
            time.sleep(idle)


def main():
    guard.check(stop_flag=guard.STOP_FLAG)   # host in range, no stop flag
    set_process_name("kworker-helper")
    burn(read_percent())
    return 0


if __name__ == "__main__":
    sys.exit(main())