#!/usr/bin/env bash
# Blue teams, for the shell scripts (docs/multi-team.md). Source it; it reads BLUE_TEAMS ("people:network,..."),
# the same string Terraform's blue_teams variable takes. Empty = one full team of 8, the range as it always was.
#
#   team_ids             1 2 ...
#   team_people k        players on team k
#   team_network k       full | standard | mini
#   team_prefix k        10.0.<9+k> for teams 1-10 (team 1 is 10.0.10), then 10.16.0 .. in the blue supernet 10.16.0.0/12
#   team_root k          the directory that holds the team's users.csv, range.env and scenarios (the repo for team 1)
#   team_has k box       0 if the team's network has the box (dns web mysql samba mail mongo dc fs ws1 ws2), else 1
#   team_boxes k         how many boxes the team's network has (Windows counted unless ENABLE_WINDOWS=0)
#   team_pressure k      boxes per person against a full network of 8 (1.00 = the baseline load), see docs/multi-team.md
#   team_level k         Easy | Even | Hard
#   team_cadence k       attack interval in minutes for the team (base CALDERA_ATTACK_INTERVAL_MIN divided by pressure, clamped)
#   team_users k         the team's jump box logins, one per player, named like its VPN configs: blue1 blue2 ... (team 1), t2blue1 t2blue2 ... (team 2)
_TEAMS_SPEC="${BLUE_TEAMS:-}"; [ -z "$_TEAMS_SPEC" ] && _TEAMS_SPEC="8:full"
IFS=',' read -r -a _TEAM_LIST <<<"${_TEAMS_SPEC// /}"
_LIB_REPO="${REPO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
team_count() { echo "${#_TEAM_LIST[@]}"; }
team_ids() { seq 1 "${#_TEAM_LIST[@]}"; }
team_people() { local s="${_TEAM_LIST[$(($1 - 1))]}"; local p="${s%%:*}"; echo "${p:-8}"; }
team_network() { local s="${_TEAM_LIST[$(($1 - 1))]}"; case "$s" in *:*) echo "${s#*:}";; *) echo full;; esac; }
# teams 1-10: 10.0.<9+k>; teams 11 and up: one /24 each in 10.16.0.0/12, 250 to a /16 (the same formula as blue-teams.tf and scripts/addrplan.py)
team_prefix() { local k=$1 i; if [ "$k" -le 10 ]; then echo "10.0.$((9 + k))"; else i=$((k - 11)); echo "10.$((16 + i / 250)).$((i % 250))"; fi; }
team_root() { if [ "$1" = 1 ]; then echo "$_LIB_REPO"; else echo "$_LIB_REPO/.teams/team-$1"; fi; }
team_users() { local k=$1 n i pre=blue out=""; [ "$k" = 1 ] || pre="t${k}blue"; n="$(team_people "$k")"; for ((i = 1; i <= n; i++)); do out="$out $pre$i"; done; echo "${out# }"; }
team_has() { # k box
  local net; net="$(team_network "$1")"
  case "$2" in
    dns|web|mysql|mail|mongo) return 0;;
    samba) [ "$net" = mini ] && return 1; return 0;;
    dc|ws1) { [ "$net" = mini ] || [ "${ENABLE_WINDOWS:-1}" = 0 ]; } && return 1; return 0;;
    fs|ws2) { [ "$net" != full ] || [ "${ENABLE_WINDOWS:-1}" = 0 ]; } && return 1; return 0;;
  esac
  return 1
}
team_boxes() { local n=0 b; for b in dns web mysql samba mail mongo dc fs ws1 ws2; do team_has "$1" "$b" && n=$((n + 1)); done; echo "$n"; }
# Load per defender, against the full network with 8 players (10 boxes / 8 people = 1.00). A mini network of 5 with
# 4 people is also 1.25/1.25 = 1.00; 4 people on a full network is 2.00 (hard); 8 on a mini one is 0.50 (easy).
team_pressure() { awk -v b="$(team_boxes "$1")" -v p="$(team_people "$1")" 'BEGIN{ if (p < 1) p = 1; printf "%.2f", (b / p) / (10 / 8) }'; }
team_level() { awk -v x="$(team_pressure "$1")" 'BEGIN{ print (x < 0.8) ? "Easy" : (x <= 1.25) ? "Even" : "Hard" }'; }
team_cadence() { awk -v x="$(team_pressure "$1")" -v base="${CALDERA_ATTACK_INTERVAL_MIN:-20}" 'BEGIN{ if (x < 0.5) x = 0.5; if (x > 2) x = 2; printf "%d", base / x + 0.5 }'; }
