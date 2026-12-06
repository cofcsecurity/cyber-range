#!/usr/bin/env python3
"""tier-6 "mail rule": copy mail from Legal into the archive mailbox.

The base mail stack has no Dovecot sieve, so Gearhart's forwarding rule is
implemented as this per-minute cron job on the mail box: every message in
range@'s Maildir/new whose From header is legal@range.internal is MOVED into
archive@'s Maildir/new (unique delivery-style filenames, so Dovecot and
Roundcube pick it up as delivered mail). It touches only those two Maildirs
and only messages from Legal; it deletes nothing.

Runs from /usr/local/lib/tier6-archive/ as root via /etc/cron.d/tier6-archive-copy.
"""

import os
import shutil
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import guard

SRC_NEW = "/home/range/Maildir/new"
DST_NEW = "/home/archive/Maildir/new"
FROM_MARK = b"legal@range.internal"


def main():
    guard.check(stop_flag=guard.STOP_FLAG)   # host in range, no stop flag
    moved = 0
    try:
        names = sorted(os.listdir(SRC_NEW))
    except OSError:
        return 0
    for name in names:
        src = os.path.join(SRC_NEW, name)
        if not os.path.isfile(src):
            continue
        with open(src, "rb") as fh:
            head = fh.read(4096)
        if FROM_MARK not in head:
            continue
        dst = os.path.join(DST_NEW, "%d.%d.%d:2,%s" % (int(time.time()), os.getpid(), moved, "S"))
        shutil.move(src, dst)
        try:   # hand it to the archive mailbox owner (uid/gid of its home)
            st = os.stat("/home/archive")
            os.chown(dst, st.st_uid, st.st_gid)
        except OSError:
            pass
        moved += 1
    return 0


if __name__ == "__main__":
    sys.exit(main())