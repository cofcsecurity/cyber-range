#!/usr/bin/env bash
# Everything to hand Blue, in one folder: ./handout/ (git-ignored, holds passwords and keys).
#   discord-message.txt        the announcement, also copied to the clipboard (macOS)
#   player-credentials.txt     every login and its password, no box names
#   acmee-brief.md, acmee-staff.md
#   vpn-configs-blue.zip       the Blue players' WireGuard configs (blue1.conf ...); vpn-configs-all.zip adds Red and Gold
#   blue-team-packet.pdf       the packet, laid out like the SECCDC team packet (scripts/range-packet.py)
# Several Blue teams (BLUE_TEAMS, docs/multi-team.md): the same files once per team in handout/team-<k>/ (that team's message,
# credentials, VPN configs and packet, its difficulty printed in the packet), so each team is handed only its own folder.
# The brief, staff roster and the all-roles VPN zip stay at the top. vpn-spares/team-<k>/ holds the spare VPN configs (.conf and a
# QR .png each) for late arrivals: organizer only, never inside a team's folder.
# Run it by hand any time; scripts/range-up.sh runs it when a build succeeds and opens the folder.
# Env: NO_OPEN=1 leaves the folder closed.
set -uo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
OUT=handout; mkdir -p "$OUT"; chmod 700 "$OUT"; rm -f "$OUT"/*.zip "$OUT"/*.pdf "$OUT"/*.html
export JUMP_IP="${JUMP_IP:-$(terraform output -raw bastion_public_ip 2>/dev/null || echo '<jump box IP>')}"
export SCORING_IP="$(terraform output -raw scoring_public_ip 2>/dev/null || echo '<scoring IP>')"
export SCORING_PRIVATE="$(terraform output -raw scoring_private_ip 2>/dev/null || echo 10.0.20.10)"
export SPECTATOR_URL="$(terraform output -raw spectator_url 2>/dev/null || true)"
[ "${ENABLE_SPECTATOR:-1}" = 0 ] && SPECTATOR_URL=""
. scripts/lib-teams.sh
rm -rf "$OUT"/team-*
cp docs/acmee-brief.md docs/acmee-staff.md "$OUT/"
if [ "$(team_count)" = 1 ]; then
  scripts/range-discord.sh > "$OUT/discord-message.txt" 2>/dev/null || echo "WARN: the Discord message could not be built" >&2   # also copies it to the clipboard
  mv -f player-credentials.txt "$OUT/" 2>/dev/null
fi
if [ "${ENABLE_VPN:-1}" != 0 ]; then
  ls vpn-configs/*.conf >/dev/null 2>&1 || scripts/vpn-configs.sh >/dev/null 2>&1
  if ls vpn-configs/*.conf >/dev/null 2>&1; then
    (cd vpn-configs && zip -q -j "../$OUT/vpn-configs-all.zip" *.conf)
    if [ "$(team_count)" = 1 ]; then (cd vpn-configs && ls blue*.conf >/dev/null 2>&1 && zip -q -j "../$OUT/vpn-configs-blue.zip" blue*.conf); fi
  else echo "WARN: no VPN configs could be fetched (scripts/vpn-configs.sh)" >&2; fi
fi
if [ "$(team_count)" = 1 ]; then
  python3 scripts/range-packet.py --out "$OUT/blue-team-packet.pdf" >/dev/null || echo "WARN: the packet PDF could not be made (needs Chrome; see $OUT/)" >&2
else
  for k in $(team_ids); do
    D="$OUT/team-$k"; mkdir -p "$D"; chmod 700 "$D"
    TEAM_ID="$k" CREDS_OUT="$D/player-credentials.txt" scripts/range-discord.sh > "$D/discord-message.txt" 2>/dev/null || echo "WARN: the Discord message for team $k could not be built" >&2
    cp docs/acmee-brief.md docs/acmee-staff.md "$D/"
    if ls vpn-configs/*.conf >/dev/null 2>&1; then
      pat="blue*.conf"; [ "$k" != 1 ] && pat="t${k}blue*.conf"
      (cd vpn-configs && ls $pat >/dev/null 2>&1 && zip -q -j "../$D/vpn-configs.zip" $pat)
    fi
    TEAM_ID="$k" python3 scripts/range-packet.py --out "$D/blue-team-packet.pdf" >/dev/null || echo "WARN: the packet PDF for team $k could not be made (needs Chrome)" >&2
  done
fi
# Spare VPN configs (VPN_SPARES): kept back for the organizer, NOT in any team's folder. Hand one to a late arrival by direct message; a team that
# needs more than it has: scripts/range-vpn-add.sh --team K --count N.
rm -rf "$OUT/vpn-spares"
if ls vpn-configs/t*spare*.conf >/dev/null 2>&1; then
  for k in $(team_ids); do
    ls vpn-configs/t${k}spare*.conf >/dev/null 2>&1 || continue
    mkdir -p "$OUT/vpn-spares/team-$k"; chmod 700 "$OUT/vpn-spares" "$OUT/vpn-spares/team-$k"
    for f in vpn-configs/t${k}spare*.conf; do
      b="$(basename "$f" .conf)"; cp "$f" "$OUT/vpn-spares/team-$k/$b.conf"
      python3 scripts/qrmini.py "$f" --png "$OUT/vpn-spares/team-$k/$b.png" --no-terminal 2>/dev/null || true
    done
  done
fi
echo "Handout ready in $PWD/$OUT/:" >&2; ls -1 "$OUT" | sed 's/^/  /' >&2
echo "Discord message: copied to the clipboard (or: pbcopy < $OUT/discord-message.txt). Send each player only their own VPN config." >&2
[ "${NO_OPEN:-0}" = 1 ] || { command -v open >/dev/null 2>&1 && open "$OUT"; }
exit 0
