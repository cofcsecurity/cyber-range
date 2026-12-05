#!/usr/bin/env bash
# tier-9 verify: read-only checks that the Free Anvils plants are in place on
# web+mongo, the Caldera profile is loaded, and nothing scored broke.
# Organizer runs this against a live range. It only reads; never modify it.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"; cd "$REPO"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
KH="$(mktemp)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10
      -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
bx() { local ip=$1; shift; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$ip" "$@" 2>/dev/null; }
FAIL=0
chk()   { local label=$1 ip=$2 cmd=$3 out; out="$(bx "$ip" "$cmd" | tr -d '\r' | head -1)";
          if [ "$out" = YES ]; then echo "  ok   $label"; else echo "  FAIL $label (got: ${out:-<empty>})"; FAIL=1; fi; }
chkre() { local label=$1 ip=$2 cmd=$3 re; out="$(bx "$ip" "$cmd" || true)";
          if printf '%s' "$out" | grep -qE "$re"; then echo "  ok   $label"; else echo "  FAIL $label"; FAIL=1; fi; }

for pair in "web 10.0.10.10" "mongo 10.0.10.80"; do
  set -- $pair; name=$1; ip=$2
  echo "--- $name ---"
  chk   "kworker user exists"        "$ip" 'id -u kworker >/dev/null 2>&1 && echo YES || echo NO'
  chk   "unit is enabled"            "$ip" 'systemctl is-enabled kworker-helper >/dev/null 2>&1 && echo YES || echo NO'
  chk   "sample files in place"      "$ip" 'test -f /usr/local/lib/kworker-helper/kworker_helper.py -a -f /usr/local/lib/kworker-helper/guard.py -a -f /usr/local/lib/kworker-helper/helper.env -a -f /usr/local/lib/kworker-helper/.installed && echo YES || echo NO'
  chk   "guard.py in helper dir"     "$ip" 'test -f /usr/local/lib/kworker-helper/guard.py && echo YES || echo NO'
  chkre "kworker crontab line"       "$ip" 'crontab -u kworker -l 2>/dev/null | grep -c "kworker_helper.py"' '^[1-9]'
  chkre "sudoers drop-in valid"      "$ip" 'sudo visudo -cf /etc/sudoers.d/range-scenario 2>&1' 'parsed OK'
  chkre "splunkd agent active"       "$ip" 'systemctl is-active splunkd' '^active$'
  chk   "shared guard installed"     "$ip" 'test -f /usr/local/lib/range-implants/guard.py && echo YES || echo NO'
  chk   "guard.env exists"           "$ip" 'test -f /etc/range-implants/guard.env && echo YES || echo NO'
  chkre "sudoers has kworker lines"  "$ip" 'sudo grep -c "^kworker " /etc/sudoers.d/range-scenario' '^[1-9]'
  chk   "manifest.d/tier-9.conf exists" "$ip" 'test -f /etc/range-implants/manifest.d/tier-9.conf && echo YES || echo NO'
  chk   "range-implants group exists" "$ip" 'getent group range-implants >/dev/null 2>&1 && echo YES || echo NO'
  chk   "journal dir mode correct"   "$ip" 'stat -c "%a" /var/lib/range-implants | grep -q 755 && echo YES || echo NO'
  chk   "journal group correct"      "$ip" 'stat -c "%G" /var/lib/range-implants/journal | grep -q range-implants && echo YES || echo NO'
  chk   "journal mode correct"       "$ip" 'stat -c "%a" /var/lib/range-implants/journal | grep -q 620 && echo YES || echo NO'
done
echo "--- caldera ---"
chkre "Free Anvils adversary loaded"  10.0.30.20 'grep -rl "Free Anvils" /opt/caldera/scenario-content/adversaries/ 2>/dev/null' '.'
chkre "start-miner ability loaded"    10.0.30.20 'grep -rl "kworker-helper" /opt/caldera/scenario-content/abilities/ 2>/dev/null' '.'
echo "--- scored services ---"
chkre "web site green"        10.0.10.10 'curl -sf -o /dev/null -w "%{http_code}" http://127.0.0.1/' '^200$'
chkre "mongo answers pings"   10.0.10.80 'mongosh --quiet --eval "db.adminCommand({ping:1}).ok" 2>/dev/null' '^1$'

[ "$FAIL" -eq 0 ] && echo "tier-9 verify: all checks passed"
exit "$FAIL"