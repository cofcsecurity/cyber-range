#!/usr/bin/env bash
# Print the Discord announcement with this build's IPs and jump box login filled in,
# and write acmee-credentials.txt and blue-bastion-credentials.txt to attach with it
# (template: docs/organizers/discord-message.md). Copies it to the clipboard on macOS.
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
# TEAM_ID=k: the message for Blue team k (its jump box login, its subnet); team 1 is the range as it always was
TEAM_ID="${TEAM_ID:-1}"; TROOT="."; PFX=10.0.10
[ "$TEAM_ID" != 1 ] && { TROOT=".teams/team-$TEAM_ID"; PFX="$(. scripts/lib-teams.sh; team_prefix "$TEAM_ID")"; }
CSV="$TROOT/setups/${RANGE_SETUP:-acme}/users.csv"
# range-handout.sh asks Terraform once and passes the answers in the environment (one `terraform output` per team would be minutes at 300 teams)
JUMP="${JUMP_IP:-$(terraform output -raw bastion_public_ip)}"
SCORING_PUB="${SCORING_IP:-$(terraform output -raw scoring_public_ip 2>/dev/null || echo '<scoring IP>')}"
SCORING_PRIV="${SCORING_PRIVATE:-$(terraform output -raw scoring_private_ip 2>/dev/null || echo 10.0.20.10)}"
SPECT="${SPECTATOR_URL-$(terraform output -raw spectator_url 2>/dev/null || true)}"
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
# optional sections: <!-- vpn --> ... <!-- /vpn --> and <!-- spectator --> ... <!-- /spectator -->
. scripts/lib-teams.sh
# the box list follows what this team's network really has (its size, ENABLE_WINDOWS): a box it lacks is not announced
DROP=" "
for b in samba dc fs; do team_has "$TEAM_ID" "$b" || DROP="${DROP}$b "; done
WS_WORD=Two; WS_S=s; RDP_VPN=", RDP to \`10.0.10.15:3389\`"
if ! team_has "$TEAM_ID" ws1; then DROP="${DROP}ws1 "; RDP_VPN=""; fi
team_has "$TEAM_ID" ws2 || { WS_WORD=One; WS_S=""; }
team_has "$TEAM_ID" dc || team_has "$TEAM_ID" ws1 || DROP="${DROP}rdp "
[ "${ENABLE_VPN:-0}" = 1 ] || DROP="${DROP}vpn "
if [ "${ENABLE_SPECTATOR:-1}" = 0 ] || [ -z "$SPECT" ]; then DROP="${DROP}spectator "; AND=" and Help"; else AND=", spectator view"; fi
row() { awk -F, -v b="$1" -v u="$2" '$1==b && $2==u {print $3}' "$CSV"; }
MSG="$(sed -n '/^## Message/,$p' docs/organizers/discord-message.md | tail -n +3 \
  | awk -v drop="$DROP" '/^<!-- [a-z0-9]+ -->$/ { if (index(drop, " " $2 " ")) skip = 1; next }
                        /^<!-- \/[a-z0-9]+ -->$/ { skip = 0; next } !skip' \
  | sed -e "s|{{JUMP_IP}}|$JUMP|g" -e "s|{{SPECTATOR_URL}}|$SPECT|g" -e "s|{{SPECTATOR_AND}}|$AND|g" -e "s|10\.0\.10\.|$PFX.|g" \
        -e "s|{{WS_WORD}}|$WS_WORD|g" -e "s|{{WS_S}}|$WS_S|g" -e "s|{{RDP_VPN}}|$RDP_VPN|g" -e "s|{{SCORING_IP}}|$SCORING_PUB|g" -e "s|{{SCORING_PRIVATE}}|$SCORING_PRIV|g")"
printf '%s\n' "$MSG"
[ -z "${NO_CLIP:-}" ] && command -v pbcopy >/dev/null && printf '%s\n' "$MSG" | pbcopy && echo "(copied to the clipboard)" >&2
TEAM_ID="$TEAM_ID" scripts/range-creds.sh "${CREDS_OUT:-acmee-credentials.txt}"
# the jump box logins are their own file (not in the ACMEE list): the bastion address and one login per Blue player, each with its own
# password. Not for the channel: send each player their own line (docs/organizers/discord-message.md).
BASTION_OUT="${BASTION_OUT:-blue-bastion-credentials.txt}"
{
  printf 'Blue jump box (bastion)\n\nhost  %s\n\nOne login per player: send each player only their own line, with their VPN config.\n\n' "$JUMP"
  printf '%-14s %s\n' username password
  for u in $(team_users "$TEAM_ID"); do
    pw="$(row bastion "$u")"; [ -n "$pw" ] || { echo "error: no jump box login $u in $CSV" >&2; exit 1; }
    printf '%-14s %s\n' "$u" "$pw"
  done
} > "$BASTION_OUT"
echo "Attach: acmee-credentials.txt, docs/acmee-brief.md, docs/acmee-staff.md; blue-bastion-credentials.txt goes to the players one line each" >&2
