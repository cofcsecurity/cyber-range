#!/usr/bin/env bash
# Fetch the WireGuard client configs (client1.conf ... clientN.conf) from the
# bastion into ./vpn-configs/ (git-ignored). Hand one file to each teammate:
# import it into the WireGuard app (macOS/Windows/Linux/iOS/Android), connect,
# and the whole range (10.0.0.0/16) is reachable directly, with range DNS.
set -euo pipefail
if [ "${ENABLE_VPN:-1}" = 0 ]; then echo "VPN disabled (ENABLE_VPN=0); skipping VPN configs. Use scripts/range-ssh.sh."; exit 0; fi
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO_DIR"
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
KH="$(mktemp)"; trap 'rm -f "$KH"' EXIT
# Refresh: fetch into a temp dir, then replace the old configs (dead keys from a
# previous build must not linger next to the new ones).
TMP="$(mktemp -d)"; trap 'rm -rf "$KH" "$TMP"' EXIT
ssh -i "$KEY" -o IdentitiesOnly=yes -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR \
  "ubuntu@$BASTION" 'sudo tar -C /etc/wireguard/clients -cf - $(sudo sh -c "cd /etc/wireguard/clients && ls *.conf")' \
  | tar -C "$TMP" -xf -
ls "$TMP"/*.conf >/dev/null 2>&1 || { echo "No client configs fetched; keeping existing ones." >&2; exit 1; }
mkdir -p vpn-configs && chmod 700 vpn-configs
rm -f vpn-configs/*.conf
mv "$TMP"/*.conf vpn-configs/
chmod 600 vpn-configs/*.conf
echo "Refreshed $(ls vpn-configs/*.conf | wc -l) VPN configs in $REPO_DIR/vpn-configs/ (one per teammate)."
