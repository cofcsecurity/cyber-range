#!/usr/bin/env bash
# Gold's manual lifeline: get Blue back into any box, Linux or Windows, from an
# organizer laptop. Works when SSH is dead, the firewall is closed or the box's
# admin accounts were changed, because it goes through SSM Run Command: the SSM
# agent on the box calls out to AWS and runs the command as root / SYSTEM.
#
#   scripts/gold-revive.sh web                 new password for the box's IT admin
#   scripts/gold-revive.sh ws1 Administrator   a named account
#   scripts/gold-revive.sh mail --check        only check the box answers over SSM
#
# What it does: sets a fresh random password on the account (creates it on a Windows
# member box if missing), removes the lockout (Linux: the sshd DenyUsers drop-in; Windows:
# the "Lockout RDP" and the guard's "range lockout" block rules; accounts are re-enabled, and on the domain
# controller the AD account is used) and prints the new password for you to hand to Blue.
# It does not fix the service the hit broke. That stays Blue's job.
#
# Needs AWS_PROFILE (env or scripts/range.env) and the AWS CLI.
# Run Command: https://docs.aws.amazon.com/systems-manager/latest/userguide/run-command.html
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/range.env" ] && . "$SCRIPT_DIR/range.env"
: "${AWS_PROFILE:?Set AWS_PROFILE (env or scripts/range.env)}"; export AWS_PROFILE AWS_PAGER=""

box="${1:-}"; acct="${2:-}"
case "$box" in
  web) ip=${BLUE_PREFIX:-10.0.10}.10 os=linux def=webdev;;     mail) ip=${BLUE_PREFIX:-10.0.10}.40 os=linux def=mailadmin;;
  mysql) ip=${BLUE_PREFIX:-10.0.10}.20 os=linux def=dbadmin;;  samba) ip=${BLUE_PREFIX:-10.0.10}.30 os=linux def=fsops;;
  dns) ip=${BLUE_PREFIX:-10.0.10}.5 os=linux def=netadmin;;    mongo) ip=${BLUE_PREFIX:-10.0.10}.80 os=linux def=mongoadmin;;
  dc|ad) ip=${BLUE_PREFIX:-10.0.10}.60 os=windows def=Administrator;;  fs) ip=${BLUE_PREFIX:-10.0.10}.50 os=windows def=Administrator;;
  ws1) ip=${BLUE_PREFIX:-10.0.10}.15 os=windows def=Administrator;;    ws2) ip=${BLUE_PREFIX:-10.0.10}.25 os=windows def=Administrator;;
  *) sed -n 2,16p "$0"; echo; echo "boxes: web mail mysql samba dns mongo dc fs ws1 ws2" >&2; exit 2;;
esac
[ "$acct" = --check ] && { acct=""; CHECK=1; } || CHECK=0
acct="${acct:-$def}"
# the name goes inside the remote command: plain account names only
printf '%s' "$acct" | grep -Eq '^[A-Za-z_][A-Za-z0-9_.-]{0,31}$' || { echo "not a plain account name: $acct" >&2; exit 2; }

id="$(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$ip" "Name=instance-state-name,Values=running" \
        --query 'Reservations[0].Instances[0].InstanceId' --output text 2>/dev/null || true)"
[ -n "$id" ] && [ "$id" != None ] || { echo "no running instance at $ip ($box)" >&2; exit 1; }

# tr is cut off by head: that is SIGPIPE, which pipefail would turn into a fatal error
pw="$( set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 14 )7a"
if [ "$CHECK" = 1 ]; then
  [ "$os" = windows ] && doc=AWS-RunPowerShellScript cmds='["hostname"]' || { doc=AWS-RunShellScript; cmds='["hostname"]'; }
elif [ "$os" = linux ]; then
  doc=AWS-RunShellScript
  cmds="[\"set -e\",\"echo '$acct:$pw' | chpasswd\",\"rm -f /etc/ssh/sshd_config.d/50-range-lockout.conf\",\"systemctl reload ssh || systemctl reload sshd\"]"
else
  doc=AWS-RunPowerShellScript
  cmds="[\"\$ErrorActionPreference='Stop'\",\"\$p = ConvertTo-SecureString '$pw' -AsPlainText -Force\",\"if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) { Set-ADAccountPassword -Identity '$acct' -Reset -NewPassword \$p; Enable-ADAccount -Identity '$acct'; Unlock-ADAccount -Identity '$acct' } elseif (Get-LocalUser -Name '$acct' -ErrorAction SilentlyContinue) { Set-LocalUser -Name '$acct' -Password \$p; Enable-LocalUser -Name '$acct' } else { New-LocalUser -Name '$acct' -Password \$p | Out-Null }\",\"Get-NetFirewallRule -DisplayName 'Lockout RDP','range lockout' -ErrorAction SilentlyContinue | Remove-NetFirewallRule\",\"Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue\"]"
fi

cid="$(aws ssm send-command --instance-ids "$id" --document-name "$doc" --timeout-seconds 60 \
         --parameters "{\"commands\":$cmds}" --query Command.CommandId --output text)"
echo "sent to $box ($id), waiting..."
for _ in $(seq 1 12); do
  sleep 5
  st="$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query Status --output text 2>/dev/null || echo Pending)"
  case "$st" in
    Success) if [ "$CHECK" = 1 ]; then echo "ok: $box answers over SSM"; else echo "done. $box  account: $acct  new password: $pw"; fi; exit 0;;
    Failed|TimedOut|Cancelled) echo "SSM command $st on $box:" >&2
      aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query StandardErrorContent --output text >&2; exit 1;;
  esac
done
echo "still running after a minute; check later: aws ssm get-command-invocation --command-id $cid --instance-id $id" >&2; exit 1
