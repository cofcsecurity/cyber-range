#!/usr/bin/env bash
# tier-7 verify: read-only checks that the Roadrunner drill is staged and the
# scored samba check still passes. Organizer runs against a live range.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"; cd "$REPO"
. scripts/implant-lib.sh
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

echo "--- samba ---"
impl_load samba tier-7
chkre "finance folder staged" 10.0.10.30 ec2-user 'sudo ls /srv/samba/shared_folder/Finance/2025 2>/dev/null | wc -l' '^[1-9]'
chk   "encryptor + guard copy"     10.0.10.30 ec2-user "test -f /usr/local/lib/rre/encryptor.py -a -f /usr/local/lib/rre/$IMPL_LIB_MOD.py -a -x /usr/local/lib/rre/trigger.sh && echo YES || echo NO"
chk   "trigger cron present"  10.0.10.30 ec2-user 'grep -q "rre/trigger.sh" /etc/cron.d/roadrunner-trigger 2>/dev/null && echo YES || echo NO'
chk   "guard infra (env+manifest+journal)" 10.0.10.30 ec2-user "sudo test -f $IMPL_ENV -a -f $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE -a -f $IMPL_JOURNAL && echo YES || echo NO"
chk   "working key present"   10.0.10.30 ec2-user "sudo test -s $IMPL_ETC/rre.key && echo YES || echo NO"
chkre "week of empty nightlies" 10.0.10.30 ec2-user 'sudo sh -c "ls /var/backups/finance/nightly-*.tar.gz 2>/dev/null | wc -l"' '^[5-9]|^[1-9][0-9]'
chkre "nightlies are empty"   10.0.10.30 ec2-user 'sudo sh -c "tar -tzf \"\$(ls /var/backups/finance/nightly-*.tar.gz | head -1)\" 2>/dev/null | wc -l"' '^0$'
chkre "good backup non-empty" 10.0.10.30 ec2-user 'sudo sh -c "tar -tzf /var/backups/finance/finance-good-*.tar.gz 2>/dev/null | wc -l"' '^[1-9]'
chk   "broken backup cron"    10.0.10.30 ec2-user 'grep -q "backup-nightly.sh" /etc/cron.d/finance-nightly-backup 2>/dev/null && echo YES || echo NO'
echo "--- caldera ---"
chk   "canonical key"         10.0.30.20 ubuntu 'sudo test -s /opt/caldera/rre-key.txt && echo YES || echo NO'
chk   "decryptor on caldera"  10.0.30.20 ubuntu 'sudo test -f /opt/caldera/rre/decryptor.py && echo YES || echo NO'
echo "--- windows fs (manual, RDP) ---"
echo "  C:\\Shares\\Finance\\2025 has ~201 generated files"
impl_load fs tier-7
echo "  $IMPL_WIN_DIR: rre-encrypt.ps1, trigger.ps1, FIRE_AT, rre.key (the directory is this team's own name for the fs box)"
echo "  Get-ScheduledTask 'Finance nightly sync' -> Ready, every minute, SYSTEM"
echo "--- scored services ---"
chkre "smbd active"           10.0.10.30 ec2-user 'systemctl is-active smb | grep -q active && echo YES || echo NO' 'YES'
chkre "scored flag.txt hash (green only while unhit)" 10.0.10.30 ec2-user 'sudo sha256sum /srv/samba/shared_folder/flag.txt 2>/dev/null | cut -d" " -f1' '^93cf2f4b0593168cc18f519de81088c47cf16aee9afc9ba8ddef1155a34c5dcb$'
chkre "samba answers SMB from web" 10.0.10.10 ubuntu 'curl -sf -o /dev/null -w "%{http_code}" http://127.0.0.1/' '^200$'

[ "$FAIL" -eq 0 ] && echo "tier-7 verify: all checks passed"
exit "$FAIL"