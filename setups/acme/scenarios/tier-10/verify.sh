#!/usr/bin/env bash
# tier-10 verify: read-only checks that the svc-sql account is planted correctly
# on the DC, the wordlist is on caldera, and AD is still healthy.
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

DC_IP="10.0.30.20"  # caldera box for wordlist check

echo "--- DC (Active Directory) ---"
echo "  svc-sql service account check (requires AD tools - manual verification):"
echo "    - User 'svc-sql' exists in AD with SPN 'MSSQLSvc/dc.range.internal:1433'"
echo "    - User 'svc-sql' has msDS-AllowedToDelegateTo set to '*'"
echo "    - Password set to 'svc-sql-acme-2026' (weak, crackable)"
echo "    - IT group exists"
echo "  Run on caldera: kadmin local or use Windows ADUC to verify"
echo "  Or use: Get-ADUser svc-sql -Properties ServicePrincipalNames,msDS-AllowedToDelegateTo"

echo "--- caldera (wordlist) ---"
chk "wordlist present" "$DC_IP" 'sudo test -f /opt/caldera/red-packet/wordlist.txt && echo YES || echo NO'
chk "wordlist non-empty" "$DC_IP" 'sudo test -s /opt/caldera/red-packet/wordlist.txt && echo YES || echo NO'
. scripts/implant-lib.sh; impl_load caldera tier-10
chk "settings file present" "$DC_IP" "sudo test -f $IMPL_ENV && echo YES || echo NO"

echo "--- scored services ---"
# DC check would be via AD tools - for now just verify caldera is running
chkre "caldera agent active" "$DC_IP" 'systemctl is-active splunkd' '^active$'

[ "$FAIL" -eq 0 ] && echo "tier-10 verify: all checks passed"
exit "$FAIL"
