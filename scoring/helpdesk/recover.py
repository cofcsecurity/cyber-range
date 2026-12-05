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

Windows boxes use the SSM lifeline (decision 2026-12-05) when
ENABLE_WIN_LIFELINE=1: recover.py resolves the box's instance id from the SSM
inventory and applies the recovery with a RunPowerShellScript command (new
password + RDP firewall rule re-enabled). With the flag off, or when the SSM
call fails, Windows tickets are refused with a pointer to the manual RDP
procedure.
"""

import os
import secrets
import sqlite3
import subprocess
import sys
import time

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


def aws(*args):
    """Run an aws CLI command. Returns (rc, output)."""
    try:
        r = subprocess.run(["aws"] + list(args), capture_output=True, text=True,
                           timeout=30)
        return r.returncode, (r.stdout + r.stderr).strip()
    except Exception as e:                                     # noqa: BLE001
        return 1, type(e).__name__


def ssm_recover_win(box, acct, pw):
    """Apply a Windows recovery over the SSM lifeline. True when applied.

    Resolves the box's instance id from its private IP, sends a
    RunPowerShellScript command (set/create the local account with the new
    password, re-enable the RDP firewall rule the lockout closed), then polls
    the command status. Returns (applied, detail).
    """
    ip = WINDOWS_IPS.get(box, "")
    rc, out = aws("ec2", "describe-instances",
                  "--filters", "Name=private-ip-address,Values=%s" % ip,
                  "--query", "Reservations[0].Instances[0].InstanceId",
                  "--output", "text")
    if rc != 0 or not out or out == "None":
        return False, "instance id lookup failed (%s)" % out
    inst = out.split()[0]
    ps = ("$ErrorActionPreference='Stop'; "
          "$p = ConvertTo-SecureString '%s' -AsPlainText -Force; "
          "if (Get-LocalUser -Name '%s' -ErrorAction SilentlyContinue) "
          "{ Set-LocalUser -Name '%s' -Password $p } "
          "else { New-LocalUser -Name '%s' -Password $p -FullName 'Recovered account' }; "
          "Enable-NetFirewallRule -DisplayName 'Remote Desktop' -ErrorAction SilentlyContinue; "
          "'recovered %s'" % (pw, acct, acct, acct, box))
    rc, out = aws("ssm", "send-command", "--instance-ids", inst,
                  "--document-name", "AWS-RunPowerShellScript",
                  "--parameters", "commands=[\"%s\"]" % ps.replace('"', '\\"'),
                  "--query", "Command.CommandId", "--output", "text")
    if rc != 0 or not out or out == "None":
        return False, "send-command failed (%s)" % out
    cid = out.split()[0]
    for _ in range(6):                       # poll up to ~30 s (timer runs every minute)
        time.sleep(5)
        rc, out = aws("ssm", "get-command", "--command-id", cid,
                      "--query", "Status", "--output", "text")
        if rc == 0 and out in ("Success", "Failed", "TimedOut", "Cancelled"):
            return out == "Success", "ssm status: %s" % out
    return False, "ssm command %s still running" % cid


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


def apply_recovery(t, env, db):
    """Apply one due access-recovery ticket. True when it was applied."""
    box, acct = t["service"], t["acct_user"]
    pw = secrets.token_urlsafe(9) + "7a"
    if box in WINDOWS_BOXES:
        if env.get("ENABLE_WIN_LIFELINE", "0") != "1":
            note(db, t["id"], "[auto] %s is a Windows box and the SSM lifeline "
                              "is off (ENABLE_WIN_LIFELINE=0); recover it over "
                              "RDP (manual procedure in the scenario ANSWERS.md)."
                              % box)
            return False
        applied, detail = ssm_recover_win(box, acct, pw)
        if applied:
            mark_applied(db, t, env, box, acct, pw)
            return True
        note(db, t["id"], "[auto] Windows SSM recovery failed (%s); left open "
                          "for Gold - manual RDP procedure in the scenario "
                          "ANSWERS.md." % detail)
        return False
    if box not in BOXES:
        note(db, t["id"], "[auto] unknown box %r; recover it by hand." % box)
        return False
    ip = BOXES[box]
    bastion, key = env.get("BASTION_HOST", ""), env.get("RECOVER_KEY", "")
    if not bastion or not key or not os.path.exists(key):
        note(db, t["id"], "[auto] recovery needs BASTION_HOST + a readable "
                          "RECOVER_KEY on the scoring box; left open for Gold "
                          "to run by hand.")
        return False
    remote = ('echo "%s:%s" | sudo chpasswd'
              ' && sudo rm -f /etc/ssh/sshd_config.d/50-range-lockout.conf'
              ' && (sudo systemctl reload ssh || sudo systemctl reload sshd)' % (acct, pw))
    rc, out = ssh_box(bastion, key, ip, GOLD_USER, remote)
    if rc == 0:
        mark_applied(db, t, env, box, acct, pw)
        return True
    note(db, t["id"], "[auto] recovery over SSH failed (%s); left open for Gold." % out)
    return False


def main():
    env = load_env(HELPDESK_ENV)
    if env.get("HD_AUTO_RECOVERY", "1") == "0":
        print("recover: HD_AUTO_RECOVERY=0, Gold-manual mode; nothing applied")
        return 0
    db_path = env.get("HELPDESK_DB", "/var/lib/helpdesk/helpdesk.db")
    try:
        db = sqlite3.connect(db_path)
        db.row_factory = sqlite3.Row
        now = int(time.time())
        due = db.execute("SELECT * FROM tickets WHERE category='access-recovery' "
                         "AND status='open' AND due_at IS NOT NULL AND due_at <= ? "
                         "ORDER BY due_at", (now,)).fetchall()
        applied = sum(1 for t in due if apply_recovery(t, env, db))
    except sqlite3.Error as e:
        sys.stderr.write("recover: %s\n" % e)
        return 1
    print("recover: %d due, %d applied" % (len(due), applied))
    return 0


if __name__ == "__main__":
    sys.exit(main())