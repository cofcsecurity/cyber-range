#!/usr/bin/env bash
# Open the coach view's tunnel as the restricted coach-tunnel login (no shell, no sudo, forwards to the coach pages only).
#   scripts/coach-tunnel.sh <scoring-ip>           over your coach VPN config (coach<N>.conf: it reaches ssh on the scoring box and nothing else)
#   scripts/coach-tunnel.sh <scoring-ip> --bastion  from an organizer's machine without the VPN, through the jump box
# Then open http://localhost:8092 (the coach login for your team). The password is the coach-tunnel line of /opt/scoring/credentials.txt.
set -euo pipefail
IP="${1:?usage: coach-tunnel.sh <scoring-ip> [--bastion]}"; shift || true
PORTS=(-L 8092:localhost:8092 -L 8095:localhost:8095); for p in $(seq 8100 8139); do PORTS+=(-L "$p:localhost:$p"); done
OPTS=(-N -o ExitOnForwardFailure=no -o StrictHostKeyChecking=accept-new -o PreferredAuthentications=password -o PubkeyAuthentication=no)
if [ "${1:-}" = --bastion ]; then
  B="$(terraform output -raw bastion_public_ip)"
  OPTS+=(-o "ProxyCommand=ssh -i ${SSH_KEY:-$HOME/Documents/range.pem} -o StrictHostKeyChecking=accept-new -W %h:%p ubuntu@$B")
fi
exec ssh "${OPTS[@]}" "${PORTS[@]}" "coach-tunnel@$IP"
