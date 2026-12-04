#!/usr/bin/env bash
# Write the player credential list: every login IT knows about (not the
# unlisted ones planted on the boxes) and its password, one
# per line, sorted by username. It does not say which system each one is for;
# finding that out is part of the job. The jump box login is handed out
# separately (range-discord.sh). Output: player-credentials.txt (untracked).
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
CSV="setups/${RANGE_SETUP:-acme}/users.csv"
OUT="${1:-player-credentials.txt}"
env_val() { grep -E "^$1=" provision/range.env | head -1 | cut -d= -f2-; }
{
  awk -F, 'NR>1 && $1!="bastion" && $5 !~ /^unlisted/ {print $2" "$3}' "$CSV"
  echo "$(env_val RANGE_USER) $(env_val RANGE_DB_PASSWORD)"
  echo "sambauser $(env_val RANGE_SMB_PASSWORD)"
  echo "$(env_val RANGE_MAILBOX_USER) $(env_val RANGE_MAIL_PASSWORD)"
} | sort -f | awk 'BEGIN { print "ACMEE accounts (username  password)\n" } { printf "%-22s %s\n", $1, $2 }' > "$OUT"
dups="$(awk 'NR>2 {print $2}' "$OUT" | sort | uniq -d)"
[ -z "$dups" ] || { echo "error: a password appears twice in $OUT:" >&2; echo "$dups" >&2; exit 1; }
echo "$(($(wc -l < "$OUT") - 2)) logins written to $OUT" >&2
