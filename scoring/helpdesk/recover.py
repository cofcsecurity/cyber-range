#!/usr/bin/env python3
"""recover.py -- apply due Help Desk access-recovery tickets (Gold automation).

A systemd timer runs `python3 /opt/scoring/helpdesk/recover.py --due` every
minute (installed by scoring/deploy.sh). For each access-recovery ticket that
is open and past its delay, this SSHes via the bastion to the box, generates a
fresh random password, chpasswd's the account, removes the planted DenyUsers
drop-in, reloads ssh, writes the new password into the ticket resolution
(visible to Blue only) and marks the ticket applied. It does NOT fix services
or close doors - that is Blue's job (plan section 5.3).

Config comes from /etc/helpdesk.env: BASTION_HOST + RECOVER_KEY (the SSH
lifeline), HD_AUTO_RECOVERY (0 = Gold-manual, the timer does nothing),
RECOVERY_COST (points per applied ticket; >0 also appends to
/var/lib/helpdesk/recovery-cost.log). Without the bastion or the key the ticket
stays open and the helper says so, for Gold to run the recovery by hand.

Linux boxes: SSH as `gold` through the bastion first; if that path is broken,
the same commands go through SSM Run Command (the agent runs on every box).
Windows boxes use SSM only, and only when ENABLE_WIN_LIFELINE=1; with it off
the ticket is left for Gold. Either way, Gold can always run the same recovery
by hand from an organizer laptop: scripts/gold-revive.sh <box> <account>.
"""

import os
import re
import secrets
import sqlite3
import subprocess
import sys
import time

import os as _os, sys as _sys
_sys.path.insert(0, _os.path.dirname(_os.path.abspath(__file__)))
import teams  # noqa: E402

HELPDESK_ENV = os.environ.get("HELPDESK_ENV", "/etc/helpdesk.env")

# the Linux boxes Blue can recover, by IP. The SSH user is `gold` on every box:
# the out-of-band management/recovery account, one consistently-named account
# everywhere, out of competition scope (provision/users.sh creates it with sudo).
BOXES = {"web": "10.0.10.10", "mail": "10.0.10.40", "mongo": "10.0.10.80",
         "mysql": "10.0.10.20", "samba": "10.0.10.30", "dns": "10.0.10.5"}
GOLD_USER = "gold"
# Windows boxes: SSM lifeline when ENABLE_WIN_LIFELINE=1, refused (manual RDP)
# otherwise. Named so the message is clear either way.
WINDOWS_BOXES = ("fs", "ws1", "ws2", "dc")
WINDOWS_IPS = {"dc": "10.0.10.60", "fs": "10.0.10.50",
               "ws1": "10.0.10.15", "ws2": "10.0.10.25"}


def _region():
    """The AWS region this box runs in: AWS_REGION, or asked from the metadata service.

    IMDSv2 (a token first, then the read): https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/configuring-instance-metadata-service.html
    """
    if os.environ.get("AWS_REGION"):
        return os.environ["AWS_REGION"]
    import urllib.request
    try:
        tok = urllib.request.urlopen(urllib.request.Request(
            "http://169.254.169.254/latest/api/token", method="PUT",
            headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"}), timeout=3).read().decode()
        return urllib.request.urlopen(urllib.request.Request(
            "http://169.254.169.254/latest/meta-data/placement/region",
            headers={"X-aws-ec2-metadata-token": tok}), timeout=3).read().decode()
    except Exception:                                          # noqa: BLE001
        return "us-east-1"


def ssm_run(ip, commands, windows):
    """Run commands on the box at `ip` through SSM Run Command. Returns (ok, detail).

    This is the lifeline that does not depend on anything Blue controls on the box
    (SSH, firewall, accounts): the SSM agent calls out to AWS over 443 and runs the
    command as root / SYSTEM. Needs boto3 and the scoring box's range-gold role.
    Run Command: https://docs.aws.amazon.com/systems-manager/latest/userguide/run-command.html
    boto3 SSM client: https://boto3.amazonaws.com/v1/documentation/api/latest/reference/services/ssm.html
    """
    try:
        import boto3
    except ImportError:
        return False, "boto3 is not installed on the scoring box"
    try:
        region = _region()
        ec2, ssm = boto3.client("ec2", region_name=region), boto3.client("ssm", region_name=region)
        res = ec2.describe_instances(Filters=[{"Name": "private-ip-address", "Values": [ip]},
                                              {"Name": "instance-state-name", "Values": ["running"]}])
        found = [i["InstanceId"] for r in res["Reservations"] for i in r["Instances"]]
        if not found:
            return False, "no running instance at %s" % ip
        inst = found[0]
        cid = ssm.send_command(InstanceIds=[inst], TimeoutSeconds=60,
                               DocumentName="AWS-RunPowerShellScript" if windows else "AWS-RunShellScript",
                               Parameters={"commands": commands})["Command"]["CommandId"]
        for _ in range(9):                       # up to ~45 s; the timer runs every minute
            time.sleep(5)
            try:
                st = ssm.get_command_invocation(CommandId=cid, InstanceId=inst)["Status"]
            except ssm.exceptions.InvocationDoesNotExist:
                continue                          # not registered yet
            if st in ("Success", "Failed", "TimedOut", "Cancelled"):
                return st == "Success", "ssm: %s" % st
        return False, "ssm command %s still running" % cid
    except Exception as e:                                     # noqa: BLE001
        return False, "%s: %s" % (type(e).__name__, str(e)[:120])


def linux_recovery_commands(acct, pw, sudo):
    """The Linux recovery: new password, lockout drop-in gone, sshd reloaded."""
    s = "sudo " if sudo else ""
    return ["echo '%s:%s' | %schpasswd" % (acct, pw, s),
            "%srm -f /etc/ssh/sshd_config.d/50-range-lockout.conf" % s,
            "(%ssystemctl reload ssh || %ssystemctl reload sshd)" % (s, s)]


def windows_recovery_commands(acct, pw):
    """The Windows recovery: new password and the account enabled (created if missing on a member box; a domain controller uses its AD account), RDP open again.

    The lockout adds a *block* rule ("Lockout RDP"), and a block beats any allow in
    Windows Firewall, so it has to be removed, not just the allow rule re-enabled.
    """
    return ["$ErrorActionPreference = 'Stop'",
            "$p = ConvertTo-SecureString '%s' -AsPlainText -Force" % pw,
            # a domain controller has no local accounts: its users are in Active Directory
            "if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) {"
            " Set-ADAccountPassword -Identity '%s' -Reset -NewPassword $p; Enable-ADAccount -Identity '%s'; Unlock-ADAccount -Identity '%s' }"
            " elseif (Get-LocalUser -Name '%s' -ErrorAction SilentlyContinue) { Set-LocalUser -Name '%s' -Password $p; Enable-LocalUser -Name '%s' }"
            " else { New-LocalUser -Name '%s' -Password $p -FullName 'Recovered account' | Out-Null }" % ((acct,) * 7),
            "Get-NetFirewallRule -DisplayName 'Lockout RDP','range lockout' -ErrorAction SilentlyContinue | Remove-NetFirewallRule",
            "Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue",
            "'recovered %s'" % acct]


def load_env(path):
    """Flat KEY=VALUE file as a dict; {} when missing/unreadable."""
    env = {}
    try:
        with open(path) as fh:
            for line in fh:
                line = line.strip()
                if line and "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    env[k.strip()] = v.strip()
    except OSError:
        pass
    return env


def ssh_box(bastion, key, ip, user, remote):
    """Run remote over SSH via the bastion. Returns (rc, output)."""
    proxy = ("ssh -i %s -o IdentitiesOnly=yes -o StrictHostKeyChecking=no "
             "-o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR "
             "-W %%h:%%p %s@%s" % (key, user, bastion))
    cmd = ["ssh", "-i", key, "-o", "IdentitiesOnly=yes",
           "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
           "-o", "BatchMode=yes", "-o", "LogLevel=ERROR",
           "-o", "ProxyCommand=" + proxy, "%s@%s" % (user, ip), remote]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        return r.returncode, (r.stdout + r.stderr).strip()
    except Exception as e:                                     # noqa: BLE001
        return 1, type(e).__name__


def note(db, tid, text):
    """Record a resolution note on an open ticket (Gold/Blue see it)."""
    db.execute("UPDATE tickets SET handler='auto', resolution=?, updated=CURRENT_TIMESTAMP WHERE id=?",
               (text, tid))
    db.commit()


def mark_applied(db, t, env, box, acct, pw):
    """Record an applied recovery on the ticket (+ the cost log when costed)."""
    db.execute("UPDATE tickets SET status='applied', handler='auto', resolution=?, "
               "new_password='', updated=CURRENT_TIMESTAMP WHERE id=?",
               ("[applied] %s's new password for %s: %s (the door is open again; "
                "the service itself is still yours to fix)." % (box, acct, pw),
                t["id"]))
    db.commit()
    if int(env.get("RECOVERY_COST", "0")) > 0:
        try:
            with open("/var/lib/helpdesk/recovery-cost.log", "a") as fh:
                fh.write("%d|ticket %s|%s|%s|%s\n"
                         % (int(time.time()), t["id"], box, acct,
                            env.get("RECOVERY_COST", "0")))
        except OSError:
            pass


# The account name is placed inside a shell (Linux) or PowerShell (Windows) command, so
# anything but a plain user name is refused. The help desk checks this too; this is the
# second line, for tickets filed before that check existed or edited in the database.
ACCOUNT_NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$")


def apply_recovery(t, env, db):
    """Apply one due access-recovery ticket. True when it was applied."""
    box, acct = t["service"], t["acct_user"]
    if not ACCOUNT_NAME.match(acct or ""):
        note(db, t["id"], "[auto] %r is not a plain account name; recover it by hand." % acct)
        return False
    pw = secrets.token_urlsafe(9) + "7a"
    if box in WINDOWS_BOXES:
        if env.get("ENABLE_WIN_LIFELINE", "0") != "1":
            note(db, t["id"], "[auto] %s is a Windows box and the Windows lifeline is off "
                              "for this event; Gold recovers it by hand (scripts/gold-revive.sh)." % box)
            return False
        ok, detail = ssm_run(teams.ip_of(box, t["requester"]), windows_recovery_commands(acct, pw), windows=True)
        if ok:
            mark_applied(db, t, env, box, acct, pw)
            return True
        note(db, t["id"], "[auto] Windows recovery over SSM failed (%s); left open for Gold "
                          "(scripts/gold-revive.sh)." % detail)
        return False
    if box not in BOXES:
        note(db, t["id"], "[auto] unknown box %r; recover it by hand." % box)
        return False
    ip = teams.ip_of(box, t["requester"])   # the requesting team's copy of the box (team 1: BOXES[box])
    # Linux: SSH through the bastion as `gold` first (fast, no AWS call). If Blue's
    # changes broke that path (sshd down, gold removed, firewall), fall back to SSM,
    # which does not depend on anything on the box but its agent.
    bastion, key = env.get("BASTION_HOST", ""), env.get("RECOVER_KEY", "")
    detail = "no SSH lifeline configured (BASTION_HOST / RECOVER_KEY)"
    if bastion and key and os.path.exists(key):
        rc, out = ssh_box(bastion, key, ip, GOLD_USER, " && ".join(linux_recovery_commands(acct, pw, sudo=True)))
        if rc == 0:
            mark_applied(db, t, env, box, acct, pw)
            return True
        detail = "SSH failed: %s" % out[:120]
    ok, sdetail = ssm_run(ip, ["set -e"] + linux_recovery_commands(acct, pw, sudo=False), windows=False)
    if ok:
        mark_applied(db, t, env, box, acct, pw)
        return True
    note(db, t["id"], "[auto] recovery failed (%s; SSM: %s); left open for Gold "
                      "(scripts/gold-revive.sh)." % (detail, sdetail))
    return False


def open_db(path):
    """Open the help desk database that already exists; never create it.

    recover.py runs as root from a timer, and the app (user helpdesk) creates the
    database on its first request. If this script created the file first it would be
    root-owned and empty, and the app could not write to it.
    """
    db = sqlite3.connect("file:%s?mode=rw" % path, uri=True)
    db.row_factory = sqlite3.Row
    return db


def run_one(env, tid):
    """`recover.py --ticket N`: Gold pressed "Run the recovery now" on an open
    ticket. Runs whatever the auto mode is, and without waiting for the delay."""
    db = open_db(env.get("HELPDESK_DB", "/var/lib/helpdesk/helpdesk.db"))
    t = db.execute("SELECT * FROM tickets WHERE id=? AND category='access-recovery' AND status='open'",
                   (tid,)).fetchone()
    if t is None:
        print("recover: ticket %s is not an open access-recovery ticket" % tid)
        return 2
    return 0 if apply_recovery(t, env, db) else 1


def main():
    env = load_env(HELPDESK_ENV)
    if len(sys.argv) == 3 and sys.argv[1] == "--ticket" and sys.argv[2].isdigit():
        return run_one(env, int(sys.argv[2]))
    if env.get("HD_AUTO_RECOVERY", "1") == "0":
        print("recover: HD_AUTO_RECOVERY=0, Gold-manual mode; nothing applied")
        return 0
    db_path = env.get("HELPDESK_DB", "/var/lib/helpdesk/helpdesk.db")
    try:
        db = open_db(db_path)
        now = int(time.time())
        due = db.execute("SELECT * FROM tickets WHERE category='access-recovery' "
                         "AND status='open' AND due_at IS NOT NULL AND due_at <= ? "
                         "ORDER BY due_at", (now,)).fetchall()
        applied = sum(1 for t in due if apply_recovery(t, env, db))
    except sqlite3.Error as e:
        if "unable to open" in str(e) or "no such table" in str(e):
            print("recover: help desk database not set up yet; nothing to do")
            return 0
        sys.stderr.write("recover: %s\n" % e)
        return 1
    print("recover: %d due, %d applied" % (len(due), applied))
    return 0


if __name__ == "__main__":
    sys.exit(main())