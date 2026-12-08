#!/usr/bin/env bash
# tier-9 verify: read-only checks that the Paper Trail plants are in place and
# nothing scored broke. Organizer runs against a live range; reads only.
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

echo "--- mongo ---"
impl_load mongo tier-9
chk   "sender + guard + marker"  10.0.10.80 ubuntu "test -f /usr/local/lib/dns-metrics/sender.py -a -f /usr/local/lib/dns-metrics/$IMPL_LIB_MOD.py -a -f /usr/local/lib/dns-metrics/.installed && echo YES || echo NO"
chkre "cron sender entry"        10.0.10.80 ubuntu 'grep -c "dns-metrics/sender.py" /etc/cron.d/tier9-dns-metrics 2>/dev/null' '^[1-9]'
chk   "dig installed"            10.0.10.80 ubuntu 'command -v dig >/dev/null && echo YES || echo NO'
chkre "customers_export seeded"  10.0.10.80 ubuntu 'mongosh --quiet --eval "db.getSiblingDB(\"appdb\").customers_export.countDocuments()" 2>/dev/null' '^[1-9]'
chk   "wipe manifest staged"     10.0.10.80 ubuntu "grep -q mongo-drop $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE 2>/dev/null && echo YES || echo NO"
echo "--- dns ---"
impl_load dns tier-9
chk   "dnsmasq active"           10.0.10.5  admin 'systemctl is-active dnsmasq | grep -q active && echo YES || echo NO'
chkre "query logging configured" 10.0.10.5  admin 'grep -c "log-queries" /etc/dnsmasq.d/range-log.conf 2>/dev/null' '^[1-9]'
chk   "redirect manifest + content staged" 10.0.10.5 admin "grep -q append-file $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE 2>/dev/null && test -f /tmp/tier9/dns-redirects.txt && echo YES || echo NO"
echo "--- web ---"
impl_load web tier-9
chkre "uploaded evidence file"   10.0.10.10 ubuntu 'ls /opt/rangeweb/uploads/9f3c1a7b2e04.txt 2>/dev/null' '.'
chk   "deface manifest + content staged" 10.0.10.10 ubuntu "grep -q write-file $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE 2>/dev/null && test -f /opt/rangeweb/uploads/defaced-news.html && echo YES || echo NO"
echo "--- caldera ---"
chkre "Paper Trail adversary"    10.0.30.20 ubuntu 'grep -rl "Paper Trail" /opt/caldera/scenario-content/adversaries/ 2>/dev/null' '.'
chkre "exfil-dns ability"        10.0.30.20 ubuntu 'grep -rl "dns-metrics/sender.py" /opt/caldera/scenario-content/abilities/ 2>/dev/null' '.'
echo "--- scored services ---"
chkre "web site green"      10.0.10.10 ubuntu 'curl -sf -o /dev/null -w "%{http_code}" http://127.0.0.1/' '^200$'
chkre "mongo answers pings" 10.0.10.80 ubuntu 'mongosh --quiet --eval "db.adminCommand({ping:1}).ok" 2>/dev/null' '^1$'
chkre "dns still resolves"  10.0.10.10 ubuntu 'dig +short +time=2 +tries=1 @10.0.10.5 web.range.internal' '10\.0\.10\.10'

[ "$FAIL" -eq 0 ] && echo "tier-9 verify: all checks passed"
exit "$FAIL"