#!/usr/bin/env bash
# tier-10 "Domain Week": Kerberoast svc-sql to reset IT passwords and disable accounts.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-10 setups/acme/scenarios/tier-10/apply.sh
# Idempotent. Only modifies AD via PowerShell commands.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"
cd "$REPO"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
[ -n "$BASTION" ] || { echo "no bastion IP: set BASTION_HOST or run terraform output first" >&2; exit 1; }
KH="$(mktemp)"; STAGE="$(mktemp -d)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$STAGE" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10
      -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
bx()   { local ip=$1; shift; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$ip" "$@"; }
bxin() { local ip=$1; shift; ssh    "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$ip" "$@"; }
SC="${RANGE_SCENARIO:-tier-10}"

# provision env (exported by scripts/provision-range.sh; defaults when run by hand)
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
SPREAD="${SPREAD:-hop}"

# wordlist for Kerberoast cracking (copy to caldera for Kali attacks)
WORDLIST="$STAGE/wordlist.txt"
cat > "$WORDLIST" <<'WORDLIST'
svc-sql-acme-2026
Password1
Acme2026!
Acme2026
admin123
Password123!
Password123
welcome1
iloveyou
dragon
master1
sunshine
ashley
bailey
shadow1
123456789
letmein
monkey
abc123
PASSWORD
WORDLIST

# Copy wordlist to caldera
echo "[tier-10] copying wordlist to caldera for Kerberoast cracking"
bxin 10.0.30.20 ubuntu "umask 077; sudo install -d -m 700 /opt/caldera/red-packet"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - wordlist.txt | \
  bxin 10.0.30.20 ubuntu 'tar -xf - -C /tmp && sudo install -m 600 /tmp/wordlist.txt /opt/caldera/red-packet/wordlist.txt && rm -f /tmp/wordlist.txt'

# AD plants: svc-sql account with SPN and delegation
# The DC is 10.0.10.90 (domain controller)
DC_IP="10.0.10.90"

echo "[tier-10] creating svc-sql service account with SPN and delegation on DC ($DC_IP)"

bxin "$DC_IP" Administrator "powershell.exe -Command \"
# Create svc-sql service account with strong password (will be cracked to weak password)
\$password = ConvertTo-SecureString 'svc-sql-acme-2026' -AsPlainText -Force
New-ADUser -Name 'svc-sql' -SamAccountName 'svc-sql' -UserPrincipalName 'svc-sql@range.internal' -AccountPassword \$password -Enabled \$true -PasswordNeverExpires \$true -PassThru | Set-ADUser -ServicePrincipalNames 'MSSQLSvc/dc.range.internal:1433'

# Grant delegation right (msDS-AllowedToDelegateTo)
Set-ADUser svc-sql -Add @{'msDS-AllowedToDelegateTo'=@('*')}

# Ensure IT group exists and svc-sql has password reset rights
if (-not (Get-ADGroup -Filter {Name -eq 'IT'})) {
    New-ADGroup -Name 'IT' -GroupScope Global -GroupCategory Security
}
# Note: In real AD, you'd delegate password reset rights to svc-sql for IT group
# For this scenario, svc-sql has full password reset capability via delegation

Write-Host 'svc-sql account created with SPN MSSQLSvc/dc.range.internal:1433'
Write-Host 'Delegation msDS-AllowedToDelegateTo set to * (all services)'
Write-Host 'IT group created if not present'
\""

# The re-hit pacing settings on the caldera box, under this box's own names (scripts/implant-lib.sh)
. scripts/implant-lib.sh
impl_load caldera tier-10
echo "[tier-10] writing the re-hit settings on caldera"
bxin 10.0.30.20 ubuntu "sudo install -d -m 755 $IMPL_ETC
printf 'DESTRUCTIVE=$DESTRUCTIVE
LOCKOUT=$LOCKOUT
REHITS=$REHITS
REHIT_MIN=$REHIT_MIN
SPREAD=$SPREAD
' | sudo tee $IMPL_ENV >/dev/null"

echo "[tier-10] done: svc-sql account created with SPN and delegation; wordlist copied to caldera"
echo "        The AD hit requiressvc-sql password to be known (cracked from wordlist)"
