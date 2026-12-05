#!/usr/bin/env bash
# tier-4 verify: read-only checks that the Leaver plants are in place and
# nothing scored broke. Organizer runs against a live range; reads only.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"; cd "$REPO"
# the mysql grant check authenticates as root with the same password
# provisioning set (provision/range.env is organizer-local, untracked)
[ -f provision/range.env ] && . provision/range.env
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
KH="$(mktemp)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10
      -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
bx() { local ip=$1 u=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$u@$ip" "$@" 2>/dev/null; }
FAIL=0
chk()   { local label=$1 ip=$2 u=$3 cmd=$4 out; out="$(bx "$ip" "$u" "$cmd" | tr -d '\r' | head -1)";
          if [ "$out" = YES ]; then echo "  ok   $label"; else echo "  FAIL $label (got: ${out:-<empty>})"; FAIL=1; fi; }
chkre() { local label=$1 ip=$2 u=$3 cmd=$4 re=$5 out; out="$(bx "$ip" "$u" "$cmd" || true)";
          if printf '%s' "$out" | grep -qE "$re"; then echo "  ok   $label"; else echo "  FAIL $label"; FAIL=1; fi; }

echo "--- web ---"
chk   "svc-backup in sudo"        10.0.10.10 ubuntu 'id -nG svc-backup 2>/dev/null | grep -qw sudo && echo YES || echo NO'
chkre "gearhart key in webdev"    10.0.10.10 ubuntu 'sudo grep -c "gearhart@laptop-2026" ~webdev/.ssh/authorized_keys 2>/dev/null' '^[1-9]'
chkre "root cron line"            10.0.10.10 ubuntu 'sudo crontab -l 2>/dev/null | grep -c "apt-refresh/refresh"' '^[1-9]'
chk   "bomb timer enabled+active" 10.0.10.10 ubuntu 'systemctl is-enabled apt-cache-refresh.timer >/dev/null 2>&1 && systemctl is-active apt-cache-refresh.timer >/dev/null 2>&1 && echo YES || echo NO'
chk   "bomb files+data"           10.0.10.10 ubuntu 'test -x /usr/local/lib/apt-refresh/refresh -a -f /usr/local/lib/apt-refresh/helper.env -a "$(ls /usr/local/lib/apt-refresh/data | wc -l)" -gt 0 && echo YES || echo NO'
chk   "shared guard"              10.0.10.10 ubuntu 'test -f /usr/local/lib/range-implants/guard.py && echo YES || echo NO'
chk   "guard.env"                 10.0.10.10 ubuntu 'test -f /etc/range-implants/guard.env && echo YES || echo NO'
chk   "manifest"                  10.0.10.10 ubuntu 'test -f /etc/range-implants/manifest.d/tier-4.conf && echo YES || echo NO'
chk   "journal"                   10.0.10.10 ubuntu 'test -f /var/lib/range-implants/journal && echo YES || echo NO'
chkre "svc-backup sudoers door"   10.0.10.10 ubuntu 'grep -c "^svc-backup " /etc/sudoers.d/range-scenario' '^[1-9]'
echo "--- mail ---"
chk   "svc-backup in sudo"        10.0.10.40 ubuntu 'id -nG svc-backup 2>/dev/null | grep -qw sudo && echo YES || echo NO'
chkre "gearhart key in mailadmin" 10.0.10.40 ubuntu 'sudo grep -c "gearhart@laptop-2026" ~mailadmin/.ssh/authorized_keys 2>/dev/null' '^[1-9]'
chk   "archive mailbox exists"    10.0.10.40 ubuntu 'sudo test -d /home/archive/Maildir/new && echo YES || echo NO'
chkre "cron copy rule"            10.0.10.40 ubuntu 'grep -c "tier4-archive/copy.py" /etc/cron.d/tier4-archive-copy 2>/dev/null' '^[1-9]'
chkre "seeded legal hint mail"    10.0.10.40 ubuntu 'sudo grep -rl "tier4-legal-hint" /home/range/Maildir /home/archive/Maildir 2>/dev/null | head -1' '.'
chk   "shared guard"              10.0.10.40 ubuntu 'test -f /usr/local/lib/range-implants/guard.py && echo YES || echo NO'
chk   "guard.env"                 10.0.10.40 ubuntu 'test -f /etc/range-implants/guard.env && echo YES || echo NO'
chk   "manifest"                  10.0.10.40 ubuntu 'test -f /etc/range-implants/manifest.d/tier-4.conf && echo YES || echo NO'
chk   "journal"                   10.0.10.40 ubuntu 'test -f /var/lib/range-implants/journal && echo YES || echo NO'
chkre "svc-backup sudoers door"   10.0.10.40 ubuntu 'grep -c "^svc-backup " /etc/sudoers.d/range-scenario' '^[1-9]'
echo "--- mysql ---"
chkre "gearhart grant is UPDATE-only" 10.0.10.20 ec2-user "sudo mysql -uroot -p'${RANGE_MYSQL_ROOT_PASSWORD:-}' -N -e \"SHOW GRANTS FOR 'gearhart'@'%'\" 2>/dev/null" 'GRANT UPDATE ON'
chk   "shared guard"              10.0.10.20 ec2-user 'test -f /usr/local/lib/range-implants/guard.py && echo YES || echo NO'
chk   "guard.env"                 10.0.10.20 ec2-user 'test -f /etc/range-implants/guard.env && echo YES || echo NO'
chk   "manifest"                  10.0.10.20 ec2-user 'test -f /etc/range-implants/manifest.d/tier-4.conf && echo YES || echo NO'
chk   "journal"                   10.0.10.20 ec2-user 'test -f /var/lib/range-implants/journal && echo YES || echo NO'
chk   "grant-abuse implant marker" 10.0.10.20 ec2-user 'test -f /usr/local/lib/tier4-abuse/.installed && echo YES || echo NO'
echo "--- caldera ---"
chkre "red packet on caldera box" 10.0.30.20 ubuntu 'sudo test -f /opt/caldera/red-packet/gearhart_id_ed25519 && echo YES || echo NO' 'YES'
echo "--- windows fs (manual, RDP) ---"
echo "  Get-LocalUser rgearhart            -> Enabled False"
echo "  Get-ScheduledTask 'ACMEE leaver check' -> Ready, hourly, SYSTEM"
echo "--- scored services ---"
chkre "web site green"     10.0.10.10 ubuntu 'curl -sf -o /dev/null -w "%{http_code}" http://127.0.0.1/' '^200$'
chkre "mail smtp answers"  10.0.10.40 ubuntu 'ss -ltn | grep -c ":25 "' '^[1-9]'
chkre "mysql answers"      10.0.10.20 ec2-user 'sudo mysql -N -e "SELECT 1" 2>/dev/null || mysql -uroot -h127.0.0.1 -N -e "SELECT 1" 2>/dev/null' '^1$'

[ "$FAIL" -eq 0 ] && echo "tier-4 verify: all checks passed"
exit "$FAIL"