#!/usr/bin/env bash
# Choose what to build: setup (topology), scenario, and on/off options.
# Writes .range-selection.env, which range-up.sh and provision-range.sh read.
#
#   range-select.sh                 menu in the terminal (toggle options by number)
#   range-select.sh --gui           macOS dialogs (use this from a Shortcut)
#   range-select.sh --preset NAME   load presets/NAME.env without asking
#   range-select.sh --last          reuse the previous selection without asking
#   range-select.sh --setup S --scenario C --set ENABLE_VPN=off --yes
#   range-select.sh --grace 30      minutes after the build before scheduled attacks start
#   range-select.sh --web-vulns sqli,xss   override the scenario's web plugins (or "none")
#   range-select.sh --list          show setups, scenarios, options, presets
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SEL="$REPO/.range-selection.env"
REG="$REPO/scripts/range-options.tsv"

MODE=tui; PRESET=""; LAST=0; YES=0; SETS=(); SETUP_ARG=""; SCEN_ARG=""; LIST=0; WEBV_ARG=""; WEB_VULNS=""; GRACE_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --gui) MODE=gui;; --tui) MODE=tui;; --yes|-y) YES=1;; --last) LAST=1;; --list) LIST=1;;
    --preset) PRESET="$2"; shift;; --setup) SETUP_ARG="$2"; shift;; --scenario) SCEN_ARG="$2"; shift;;
    --set) SETS+=("$2"); shift;;
    --web-vulns) WEBV_ARG="$2"; shift;;
    --grace) GRACE_ARG="$2"; shift;;
    -h|--help) sed -n 2,12p "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 2;;
  esac; shift
done

opt_rows() { grep -v '^#' "$REG" | grep -v '^$'; }
opt_keys() { opt_rows | cut -d'|' -f1; }
opt_field() { opt_rows | awk -F'|' -v k="$1" -v f="$2" '$1==k{print $f}'; }
getv() { eval "echo \${$1:-}"; }
norm() { case "$1" in on|1|true|yes) echo 1;; *) echo 0;; esac; }

setups() { for f in "$REPO"/setups/*/setup.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
scenarios() { for f in "$REPO/setups/$1"/scenarios/*/scenario.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
meta() { ( . "$1"; eval "echo \"\${$2:-}\"" ); }

if [ "$LIST" = 1 ]; then
  echo "Setups and scenarios:"
  for s in $(setups); do
    echo "  $s - $(meta "$REPO/setups/$s/setup.env" SETUP_DESC)"
    for c in $(scenarios "$s"); do echo "      $c - $(meta "$REPO/setups/$s/scenarios/$c/scenario.env" SCENARIO_DESC)"; done
  done
  echo "Options:"; opt_rows | awk -F'|' '{printf "  %-16s default %s  %s\n",$1,$2,$4}'
  echo "Presets:"; for p in "$REPO"/presets/*.env; do echo "  $(basename "$p" .env) - $(meta "$p" PRESET_DESC)"; done
  exit 0
fi

# defaults, then previous selection (if --last or interactive), then preset, then flags
RANGE_SETUP=acme; RANGE_SCENARIO=baseline; GRACE_MIN=10
for k in $(opt_keys); do eval "$k=$(opt_field "$k" 2)"; done
[ -f "$SEL" ] && { [ "$LAST" = 1 ] || [ -z "$PRESET$SETUP_ARG" ]; } && . "$SEL"
if [ -n "$PRESET" ]; then
  [ -f "$REPO/presets/$PRESET.env" ] || { echo "no such preset: $PRESET (try --list)" >&2; exit 2; }
  . "$REPO/presets/$PRESET.env"
fi
[ -n "$SETUP_ARG" ] && RANGE_SETUP="$SETUP_ARG"
[ -n "$SCEN_ARG" ] && RANGE_SCENARIO="$SCEN_ARG"
[ -n "$WEBV_ARG" ] && WEB_VULNS="$WEBV_ARG"
[ -n "$GRACE_ARG" ] && GRACE_MIN="$GRACE_ARG"
for kv in ${SETS[@]+"${SETS[@]}"}; do k="${kv%%=*}"; v="${kv#*=}"; k=$(echo "$k" | tr a-z A-Z)
  [ "$k" = GRACE ] && { GRACE_MIN="$v"; continue; }
  case "$k" in ENABLE_*) ;; *) k="ENABLE_$k";; esac
  opt_keys | grep -qx "$k" || { echo "unknown option: $k" >&2; exit 2; }; eval "$k=$(norm "$v")"; done

# apply dependencies: scenario NEEDS switch things on, dependents switch off with their parent
enforce() {
  local c needs k n
  [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$RANGE_SCENARIO/scenario.env" ] && for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$RANGE_SCENARIO/scenario.env" NEEDS); do eval "$n=1"; done
  for _ in 1 2 3; do
    for k in $(opt_keys); do
      [ "$(getv "$k")" = 1 ] || continue
      for n in $(opt_field "$k" 5); do eval "$n=1"; done
    done
  done
}
# turning a parent off must also turn off what needs it (when it was not forced by a scenario)
cascade_off() { local k n; for _ in 1 2 3; do for k in $(opt_keys); do for n in $(opt_field "$k" 5); do [ "$(getv "$n")" = 0 ] && eval "$k=0"; done; done; done; }

pick_tui() {
  local i s c
  while :; do
    echo; echo "=== Range builder ==="
    echo "Setup:    $RANGE_SETUP"; echo "Scenario: $RANGE_SCENARIO$([ -n "$WEB_VULNS" ] && echo "   (custom web set)")"
    echo "Options:"
    i=0; for k in $(opt_keys); do i=$((i+1)); printf "  %d) [%s] %s - %s\n" "$i" "$([ "$(getv "$k")" = 1 ] && echo x || echo ' ')" "$(opt_field "$k" 3)" "$(opt_field "$k" 4)"; done
    echo "  Grace period: ${GRACE_MIN} min before scheduled attacks start   (g to change)"
    echo "  s) change setup   c) change scenario   w) web extras   p) load preset   b) BUILD   q) quit"
    read -r -p "> " a || exit 1
    case "$a" in
      [0-9]*) k=$(opt_keys | sed -n "${a}p"); [ -n "$k" ] && { if [ "$(getv "$k")" = 1 ]; then eval "$k=0"; cascade_off; else eval "$k=1"; enforce; fi; };;
      s) echo "Setups: $(setups | tr '\n' ' ')"; read -r -p "setup: " s; [ -d "$REPO/setups/$s" ] && { RANGE_SETUP="$s"; RANGE_SCENARIO=$(scenarios "$s" | head -1); };;
      c) echo "Scenarios: $(scenarios "$RANGE_SETUP" | tr '\n' ' ')"; read -r -p "scenario: " c; [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" ] && { RANGE_SCENARIO="$c"; enforce; };;
      g) read -r -p "grace period in minutes: " GRACE_MIN;;
      w) echo "Plugins: $(ls "$REPO/provision/web/vulns" | sed 's/\.py$//' | tr '\n' ' ')"; echo "(comma list, 'none', or empty for the scenario default)"; read -r -p "web plugins: " WEB_VULNS;;
      p) echo "Presets: $(cd "$REPO/presets" && ls *.env | sed 's/\.env$//' | tr '\n' ' ')"; read -r -p "preset: " p; [ -f "$REPO/presets/$p.env" ] && { . "$REPO/presets/$p.env"; enforce; };;
      b|B|"") return 0;; q|Q) exit 1;;
    esac
  done
}

pick_gui() {
  local out s c keys labels sel list defaults k
  s=$(osascript -e "choose from list {$(setups | sed 's/.*/"&"/' | paste -sd, -)} with title \"Cyber Range\" with prompt \"Setup\" default items {\"$RANGE_SETUP\"}") || exit 1
  [ "$s" = false ] && exit 1; RANGE_SETUP="$s"
  c=$(osascript -e "choose from list {$(scenarios "$s" | sed 's/.*/"&"/' | paste -sd, -)} with title \"Cyber Range\" with prompt \"Scenario on $s\" default items {\"$RANGE_SCENARIO\"}") || exit 1
  [ "$c" = false ] && exit 1; RANGE_SCENARIO="$c"
  list=""; defaults=""
  for k in $(opt_keys); do l="$(opt_field "$k" 3)"; list="$list\"$l\","; [ "$(getv "$k")" = 1 ] && defaults="$defaults\"$l\","; done
  sel=$(osascript -e "choose from list {${list%,}} with title \"Cyber Range\" with prompt \"Options (cmd-click to toggle)\" default items {${defaults%,}} with multiple selections allowed and empty selection allowed") || exit 1
  [ "$sel" = false ] && exit 1
  g=$(osascript -e "text returned of (display dialog \"Grace period in minutes before scheduled attacks start\" default answer \"$GRACE_MIN\" with title \"Cyber Range\")") || exit 1
  GRACE_MIN="$g"
  for k in $(opt_keys); do l="$(opt_field "$k" 3)"; case ", $sel, " in *", $l, "*) eval "$k=1";; *) eval "$k=0";; esac; done
  cascade_off; enforce
}

enforce
if [ "$YES" = 0 ] && [ -z "$PRESET" ] && [ "$LAST" = 0 ] && [ -z "$SETUP_ARG$SCEN_ARG" ] && [ ${#SETS[@]} -eq 0 ]; then
  if [ "$MODE" = gui ]; then pick_gui; else pick_tui; fi
fi
cascade_off; enforce
case "$GRACE_MIN" in ""|*[!0-9]*) echo "grace period must be a whole number of minutes" >&2; exit 2;; esac
# the selection file is sourced later by bash and zsh: allow plain names only
case "$RANGE_SETUP$RANGE_SCENARIO" in *[!A-Za-z0-9_-]*) echo "setup and scenario names: letters, digits, - and _ only" >&2; exit 2;; esac
case "$WEB_VULNS" in *[!a-z0-9_,]*) echo "web plugin list: names separated by commas (for example sqli,xss)" >&2; exit 2;; esac
[ -f "$REPO/setups/$RANGE_SETUP/setup.env" ] || { echo "unknown setup: $RANGE_SETUP" >&2; exit 2; }
[ -f "$REPO/setups/$RANGE_SETUP/scenarios/$RANGE_SCENARIO/scenario.env" ] || { echo "unknown scenario '$RANGE_SCENARIO' for $RANGE_SETUP" >&2; exit 2; }
{
  echo "# written by scripts/range-select.sh $(date '+%F %T')"
  echo "RANGE_SETUP=$RANGE_SETUP"; echo "RANGE_SCENARIO=$RANGE_SCENARIO"; echo "WEB_VULNS=$WEB_VULNS"; echo "GRACE_MIN=$GRACE_MIN"
  for k in $(opt_keys); do echo "$k=$(getv "$k")"; done
} > "$SEL"
echo "Selection: setup=$RANGE_SETUP scenario=$RANGE_SCENARIO"
printf "  %-24s %s\n" "Grace period" "${GRACE_MIN} min"
printf "  %-24s %s\n" "Web extras" "$([ -n "$WEB_VULNS" ] && echo custom || echo "scenario default")"
for k in $(opt_keys); do printf "  %-24s %s\n" "$(opt_field "$k" 3)" "$([ "$(getv "$k")" = 1 ] && echo on || echo off)"; done
