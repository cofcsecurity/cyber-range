#!/usr/bin/env bash
# Kill switch for the planted scenario implants. Run from the organizer's
# laptop, against a live range.
#
#   scripts/scenario-stop.sh           stop everything: write the stop flag on
#                                      every Linux blue box and pause the
#                                      Caldera attack timer
#   scripts/scenario-stop.sh --resume  clear the flag and resume the timer
#
# Implants poll the flag (sim/guard.py, sim/Guard.ps1) and exit within a few
# seconds; the Caldera timer pause stops any further scheduled operations.
#
# Windows boxes (fs .50, ws1 .15, ws2 .25) have no SSH channel: pausing the
# timer stops future Caldera triggers, and a Windows implant that is already
# running exits when it next checks its flag. To stop one mid-run, write
# C:\ProgramData\range-implants\STOP over RDP, or run the scenario's stop
# ability through Caldera while its agent is alive. Each scenario's ANSWERS.md
# lists the flag paths.
#
# Env: SSH_KEY (default ~/Documents/range.pem), BASTION_HOST (default: terraform output).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO_DIR"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
[ -n "$BASTION" ] || { echo "no bastion IP: set BASTION_HOST or run terraform output" >&2; exit 1; }
KH="$(mktemp)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
box() { local ip=$1 user=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }

MODE=stop
case "${1:-}" in
  --resume) MODE=resume ;;
  "") ;;
  *) echo "usage: $0 [--resume]" >&2; exit 2 ;;
esac

FLAG=/etc/range-implants/STOP
# Linux blue boxes that can host implants (same list provision-range.sh uses)
BOXES=("10.0.10.5 admin" "10.0.10.10 ubuntu" "10.0.10.20 ec2-user" "10.0.10.30 ec2-user" "10.0.10.40 ubuntu" "10.0.10.80 ubuntu")
FAIL=0
if [ "$MODE" = stop ]; then
  CMD="sudo mkdir -p /etc/range-implants && sudo touch $FLAG && echo stop-flag-set"
else
  CMD="sudo rm -f $FLAG && echo stop-flag-cleared"
fi
for row in "${BOXES[@]}"; do
  read -r ip user <<<"$row"
  if out="$(box "$ip" "$user" "$CMD" 2>&1)"; then
    echo "[stop] $ip: $out"
  else
    echo "[stop] $ip: FAILED ($out)" >&2; FAIL=1
  fi
done
# Caldera: pause/resume the scheduled attacks
if [ "$MODE" = stop ]; then
  CCMD='sudo systemctl stop caldera-attack.timer && echo scheduled-attacks-paused'
else
  CCMD='sudo systemctl start caldera-attack.timer && echo scheduled-attacks-resumed'
fi
if out="$(box 10.0.30.20 ubuntu "$CCMD" 2>&1)"; then
  echo "[stop] caldera: $out"
else
  echo "[stop] caldera: FAILED ($out)" >&2; FAIL=1
fi
echo "[stop] windows (fs .50, ws1 .15, ws2 .25): no SSH channel - timer paused;"
echo "       write C:\\ProgramData\\range-implants\\STOP over RDP to stop a running implant"
exit $FAIL
