#!/usr/bin/env bash
# Print the Discord announcement with this build's IPs and logins filled in
# (template: docs/organizers/discord-message.md). Copies it to the clipboard on macOS.
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
CSV="setups/${RANGE_SETUP:-acme}/users.csv"
JUMP="${JUMP_IP:-$(terraform output -raw bastion_public_ip)}"
SCORING_PUB="$(terraform output -raw scoring_public_ip 2>/dev/null || echo '<scoring IP>')"
SCORING_PRIV="$(terraform output -raw scoring_private_ip 2>/dev/null || echo 10.0.20.10)"
row() { awk -F, -v b="$1" -v u="$2" '$1==b && $2==u {print $3}' "$CSV"; }
FOOT_USER="$(awk -F, '$1=="web" && /FOOTHOLD/ {print $2}' "$CSV")"
MSG="$(sed -n '/^## Message/,$p' docs/organizers/discord-message.md | tail -n +3 \
  | sed -e "s|{{JUMP_IP}}|$JUMP|g" -e "s|{{PLAYER_USER}}|player|g" -e "s|{{PLAYER_PASSWORD}}|$(row bastion player)|g" \
        -e "s|{{FOOTHOLD_USER}}|$FOOT_USER|g" -e "s|{{FOOTHOLD_PASSWORD}}|$(row web "$FOOT_USER")|g" \
        -e "s|{{SCORING_IP}}|$SCORING_PUB|g" -e "s|{{SCORING_PRIVATE}}|$SCORING_PRIV|g")"
printf '%s\n' "$MSG"
command -v pbcopy >/dev/null && printf '%s\n' "$MSG" | pbcopy && echo "(copied to the clipboard)" >&2
