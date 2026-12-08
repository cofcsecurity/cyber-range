#!/usr/bin/env bash
# tier-4 verify: read-only checks that the Attack Surface plants are in place
# on mail (Redis without auth, SSH key for mailadmin, guard.py + guard.env),
# the wordlist reached caldera, and the scored mail checks still pass.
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

MAIL_IP="10.0.10.20"
. scripts/implant-lib.sh; impl_load "$(impl_box_of_ip "$MAIL_IP")" tier-4   # this box's names for the deployed guard
CALDERA_IP="10.0.30.20"

echo "--- mail (Redis door) ---"
chkre "redis listens on 0.0.0.0:6379" "$MAIL_IP" \
  "ss -tlnp 2>/dev/null | grep -c ':6379 '" '^[1-9]'
chk   "redis answers without auth"   "$MAIL_IP" \
  'redis-cli -h 127.0.0.1 ping 2>/dev/null | grep -qx PONG && echo YES || echo NO'
chk   "redis has no requirepass"     "$MAIL_IP" \
  '! grep -qE "^requirepass " /etc/redis/redis.conf && echo YES || echo NO'

echo "--- mail (SSH key door) ---"
chk   "mailadmin authorized_keys exists" "$MAIL_IP" \
  'test -s /home/mailadmin/.ssh/authorized_keys && echo YES || echo NO'
chk   "shared guard installed"           "$MAIL_IP" \
  "test -f $IMPL_SHARED_GUARD && echo YES || echo NO"
chk   "settings file installed"          "$MAIL_IP" \
  "test -f $IMPL_ENV && echo YES || echo NO"

echo "--- caldera (red packet) ---"
chk   "wordlist present" "$CALDERA_IP" \
  'sudo test -s /opt/caldera/red-packet/wordlist.txt && echo YES || echo NO'
chk   "redis key present" "$CALDERA_IP" \
  'sudo test -s /opt/caldera/red-packet/redis_key && echo YES || echo NO'

echo "--- scored services ---"
chk   "postfix active"  "$MAIL_IP" 'systemctl is-active postfix 2>/dev/null | grep -qx active && echo YES || echo NO'
chk   "dovecot active"  "$MAIL_IP" 'systemctl is-active dovecot 2>/dev/null | grep -qx active && echo YES || echo NO'
chk   "organizer login (ubuntu)" "$MAIL_IP" 'id ubuntu >/dev/null 2>&1 && echo YES || echo NO'

[ "$FAIL" -eq 0 ] && echo "tier-4 verify: all checks passed"
exit "$FAIL"