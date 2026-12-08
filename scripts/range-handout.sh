#!/usr/bin/env bash
# Everything to hand Blue, in one folder: ./handout/ (git-ignored, holds passwords and keys).
#   discord-message.txt        the announcement, also copied to the clipboard (macOS)
#   acmee-credentials.txt     every login and its password, no box names
#   blue-bastion-credentials.txt  the jump box: one login per Blue player, each with its own password (send each player only their line)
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
  mv -f acmee-credentials.txt blue-bastion-credentials.txt "$OUT/" 2>/dev/null
fi
if [ "${ENABLE_VPN:-1}" != 0 ]; then
  ls vpn-configs/*.conf >/dev/null 2>&1 || scripts/vpn-configs.sh >/dev/null 2>&1
  if ls vpn-configs/*.conf >/dev/null 2>&1; then
    (cd vpn-configs && zip -q -j "../$OUT/vpn-configs-all.zip" *.conf)
    if [ "$(team_count)" = 1 ]; then (cd vpn-configs && ls blue*.conf >/dev/null 2>&1 && zip -q -j "../$OUT/vpn-configs-blue.zip" blue*.conf); fi
  else echo "WARN: no VPN configs could be fetched (scripts/vpn-configs.sh)" >&2; fi
fi
# Spare VPN configs (VPN_SPARES): kept back for the organizer, NOT in any team's folder. Hand one to a late arrival by direct message; a team
# that needs more than it has: scripts/range-vpn-add.sh --team K --count N.
# The VPN config names are sorted into per-team lists in ONE pass (not a directory listing per team), so the work is linear in the teams.
rm -rf "$OUT/vpn-spares"; W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
if ls vpn-configs/*.conf >/dev/null 2>&1; then
  (cd vpn-configs && ls | grep '\.conf$') | awk '
    /^blue[0-9]+\.conf$/ {print "1\tblue\t" $0; next}
    /^t[0-9]+blue[0-9]+\.conf$/ {k=$0; sub(/^t/,"",k); sub(/blue.*/,"",k); print k "\tblue\t" $0; next}
    /^t[0-9]+spare[0-9]+\.conf$/ {k=$0; sub(/^t/,"",k); sub(/spare.*/,"",k); print k "\tspare\t" $0; next}' | sort -n -k1,1 -s |
    awk -F'\t' -v w="$W" '$1 != cur { if (cur != "") { close(w "/" cur ".blue"); close(w "/" cur ".spare") } cur = $1 } {print $3 > (w "/" $1 "." $2)}'
fi
spares_for() { # team
  local k="$1" f b
  [ -s "$W/$k.spare" ] || return 0
  mkdir -p "$OUT/vpn-spares/team-$k"; chmod 700 "$OUT/vpn-spares" "$OUT/vpn-spares/team-$k"
  while read -r f; do b="${f%.conf}"; cp "vpn-configs/$f" "$OUT/vpn-spares/team-$k/$f"
    python3 scripts/qrmini.py "vpn-configs/$f" --png "$OUT/vpn-spares/team-$k/$b.png" --no-terminal 2>/dev/null || true; done < "$W/$k.spare"
}
if [ "$(team_count)" = 1 ]; then
  python3 scripts/range-packet.py --out "$OUT/blue-team-packet.pdf" >/dev/null || echo "WARN: the packet PDF could not be made (needs Chrome; see $OUT/)" >&2
  spares_for 1
else
  # Several teams: each team's folder is made by its own job, HANDOUT_JOBS at a time (default 4: each job runs a headless Chrome for the
  # packet). Nothing a job does depends on another team. A failed team is reported, the others still finish.
  team_pack() {
    local k="$1" D="$OUT/team-$1"
    mkdir -p "$D"; chmod 700 "$D"
    NO_CLIP=1 TEAM_ID="$k" CREDS_OUT="$D/acmee-credentials.txt" BASTION_OUT="$D/blue-bastion-credentials.txt" scripts/range-discord.sh > "$D/discord-message.txt" 2>/dev/null || echo "WARN: the Discord message for team $k could not be built" >&2
    cp docs/acmee-brief.md docs/acmee-staff.md "$D/"
    [ -s "$W/$k.blue" ] && (cd vpn-configs && zip -q -j "../$D/vpn-configs.zip" -@ < "$W/$k.blue")
    TEAM_ID="$k" python3 scripts/range-packet.py --out "$D/blue-team-packet.pdf" >/dev/null || echo "WARN: the packet PDF for team $k could not be made (needs Chrome)" >&2
    spares_for "$k"
  }
  export OUT W; export -f team_pack spares_for
  team_ids | xargs -P "${HANDOUT_JOBS:-4}" -I{} bash -c 'team_pack {}'
fi
echo "Handout ready in $PWD/$OUT/:" >&2; ls -1 "$OUT" | sed 's/^/  /' >&2
echo "Discord message: copied to the clipboard (or: pbcopy < $OUT/discord-message.txt). Send each player only their own VPN config and their own line of blue-bastion-credentials.txt." >&2
[ "${NO_OPEN:-0}" = 1 ] || { command -v open >/dev/null 2>&1 && open "$OUT"; }
exit 0
