#!/usr/bin/env bash
# tier-8 verify: read-only checks that the Phish Fry plants are in place and
# the scored mail/web checks still pass. Organizer runs against a live range.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"; cd "$REPO"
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

echo "--- mail ---"
chkre "relay widened to the range" 10.0.10.40 ubuntu 'sudo postconf -n | grep "^mynetworks" ' '10\.0\.0\.0/16'
chkre "outside sending cut"        10.0.10.40 ubuntu 'sudo postconf -n | grep "^default_transport"' 'error'
chk   "postfix active"             10.0.10.40 ubuntu 'systemctl is-active postfix | grep -q active && echo YES || echo NO'
# tier-6's mail rule moves From-legal mail out of range@'s Maildir into the
# archive box every minute, so the seeded phish may live in either place.
chkre "phish in range/archive mailbox" 10.0.10.40 ubuntu 'sudo grep -rl "tier8-phish-1" /home/range/Maildir /home/archive/Maildir 2>/dev/null | head -1' '.'
chkre "phish in billing mailbox"   10.0.10.40 ubuntu 'sudo grep -rl "tier8-phish-2" /home/billing/Maildir 2>/dev/null | head -1' '.'
chkre "phish in ops mailbox"       10.0.10.40 ubuntu 'sudo grep -rl "tier8-phish-3" /home/ops/Maildir 2>/dev/null | head -1' '.'
chk   "flood guard staged"         10.0.10.40 ubuntu 'test -f /usr/local/lib/range-implants/guard.py && echo YES || echo NO'
chk   "flood guard.env staged"     10.0.10.40 ubuntu 'test -f /etc/range-implants/guard.env && echo YES || echo NO'
chk   "flood manifest staged"      10.0.10.40 ubuntu 'grep -q relay-flood /etc/range-implants/manifest.d/tier-8.conf && echo YES || echo NO'
chk   "flood sudoers door"         10.0.10.40 ubuntu 'sudo grep -q "disrupt relay-flood" /etc/sudoers.d/range-scenario-tier8 && echo YES || echo NO'
echo "--- web ---"
chkre "attachment staged"          10.0.10.10 ubuntu 'test -f /opt/rangeweb/brochures/settlement.ps1 && echo YES || echo NO' 'YES'
chkre "attachment downloadable"    10.0.10.10 ubuntu 'curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1/download?file=settlement.ps1"' '^200$'
echo "--- windows ws1 (manual, RDP) ---"
echo "  Get-ItemProperty HKLM:\\SOFTWARE\\Microsoft\\Windows\\PowerShell\\ScriptBlockLogging -> EnableScriptBlockLogging 1"
echo "  Get-ScheduledTask 'ACMEE settlement reminder' -> Ready, every minute, SYSTEM"
echo "  after T+30: C:\\Users\\Public\\settlement.ps1 + updater.exe process under aturing"
echo "--- scored services ---"
chkre "web site green"   10.0.10.10 ubuntu 'curl -sf -o /dev/null -w "%{http_code}" http://127.0.0.1/' '^200$'
chkre "mail smtp up"     10.0.10.40 ubuntu 'ss -ltn | grep -c ":25 "' '^[1-9]'
chkre "mail imap up"     10.0.10.40 ubuntu 'ss -ltn | grep -c ":143 "' '^[1-9]'

[ "$FAIL" -eq 0 ] && echo "tier-8 verify: all checks passed"
exit "$FAIL"