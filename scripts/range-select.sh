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
#   range-select.sh --practice 60   practice length in minutes (prunes the runsheet past it)
#   range-select.sh --web-vulns sqli,xss   override the scenario's web plugins (or "none")
#   range-select.sh --list          show setups, scenarios, options, presets
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SEL="$REPO/.range-selection.env"
REG="$REPO/scripts/range-options.tsv"
SREG="$REPO/scripts/range-settings.tsv"   # values that are not on/off

MODE=tui; PRESET=""; LAST=0; YES=0; SETS=(); SETUP_ARG=""; SCEN_ARG=""; SCENS_ARG=""; LIST=0; WEBV_ARG=""; WEB_VULNS=""; GRACE_ARG=""; PRACTICE_ARG=""; VALS=(); PLANTS_ARG=()
while [ $# -gt 0 ]; do
  case "$1" in
    --gui) MODE=gui;; --tui) MODE=tui;; --yes|-y) YES=1;; --last) LAST=1;; --list) LIST=1;;
    --preset) PRESET="$2"; shift;; --setup) SETUP_ARG="$2"; shift;; --scenario) SCEN_ARG="$2"; shift;;
    --scenarios) SCENS_ARG="$2"; shift;;                 # mix and match: "tier-4 tier-6" or tier-4,tier-6
    --set) SETS+=("$2"); shift;;
    --value) VALS+=("$2"); shift;;                       # a setting: --value REHIT_MIN=20
    --plants) PLANTS_ARG+=("$2"); shift;;                # per-plant: --plants tier-4:-leaver-bomb,-leaver-fs-hit
    --web-vulns) WEBV_ARG="$2"; shift;;
    --grace) GRACE_ARG="$2"; shift;;
    --practice) PRACTICE_ARG="$2"; shift;;
    -h|--help) sed -n 2,12p "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 2;;
  esac; shift
done

opt_rows() { grep -v '^#' "$REG" | grep -v '^$'; }
opt_keys() { opt_rows | cut -d'|' -f1; }
opt_field() { opt_rows | awk -F'|' -v k="$1" -v f="$2" '$1==k{print $f}'; }
set_rows() { [ -f "$SREG" ] && grep -v '^#' "$SREG" | grep -v '^$'; }
set_keys() { set_rows | cut -d'|' -f1; }
set_field() { set_rows | awk -F'|' -v k="$1" -v f="$2" '$1==k{print $f}'; }
getv() { eval "echo \${$1:-}"; }
norm() { case "$1" in on|1|true|yes) echo 1;; *) echo 0;; esac; }

# validate a setting value against its "allowed" spec (int | int:lo-hi | a,b,c | file | "")
set_valid() { local k=$1 v=$2 spec; spec="$(set_field "$k" 4)"
  case "$spec" in
    "" ) return 0;;
    file) [ -z "$v" ] && return 0; [ -f "$REPO/setups/${RANGE_SETUP:-acme}/runsheets/$v.tsv" ] && return 0; return 1;;
    int) case "$v" in ''|*[!0-9]*) return 1;; *) return 0;; esac;;
    int:*) case "$v" in ''|*[!0-9]*) return 1;; esac
           local lo="${spec#int:}"; local hi="${lo#*-}"; lo="${lo%-*}"
           [ "$v" -ge "$lo" ] && [ "$v" -le "$hi" ];;
    *) case ",$spec," in *",$v,"*) return 0;; *) return 1;; esac;;
  esac
}

setups() { for f in "$REPO"/setups/*/setup.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
scenarios() { for f in "$REPO/setups/$1"/scenarios/*/scenario.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
meta() { ( . "$1"; eval "echo \"\${$2:-}\"" ); }

if [ "$LIST" = 1 ]; then
  echo "Setups and scenarios:"
  for s in $(setups); do
    echo "  $s - $(meta "$REPO/setups/$s/setup.env" SETUP_DESC)"
    for c in $(scenarios "$s"); do echo "      $c - $(meta "$REPO/setups/$s/scenarios/$c/scenario.env" SCENARIO_DESC)"; done
  done
  echo "Options:"; opt_rows | awk -F'|' '{printf "  %-18s default %s  %s\n",$1,$2,$4}'
  echo "Settings:"; set_rows | awk -F'|' '{printf "  %-18s default %-8s %s\n",$1,($2==""?"(none)":$2),$3}'
  echo "Presets:"; for p in "$REPO"/presets/*.env; do echo "  $(basename "$p" .env) - $(meta "$p" PRESET_DESC)"; done
  echo "Runsheets:"; for r in "$REPO"/setups/*/runsheets/*.tsv; do [ -f "$r" ] && echo "  $(basename "$r" .tsv)"; done
  exit 0
fi

# defaults, then previous selection (if --last or interactive), then preset, then flags
RANGE_SETUP=acme; RANGE_SCENARIO=baseline; RANGE_SCENARIOS=""; GRACE_MIN=10; GRACE_TYPED=0; PRACTICE_MIN=120; PLANTS_OFF=""; CALDERA_ADVERSARIES=""
for k in $(opt_keys); do eval "$k=$(opt_field "$k" 2)"; done
for k in $(set_keys); do eval "$k=\"\$(set_field "$k" 2)\""; done
[ -f "$SEL" ] && { [ "$LAST" = 1 ] || [ -z "$PRESET$SETUP_ARG" ]; } && . "$SEL"
if [ -n "$PRESET" ]; then
  [ -f "$REPO/presets/$PRESET.env" ] || { echo "no such preset: $PRESET (try --list)" >&2; exit 2; }
  . "$REPO/presets/$PRESET.env"
fi
[ -n "$SETUP_ARG" ] && RANGE_SETUP="$SETUP_ARG"
[ -n "$SCEN_ARG" ] && { RANGE_SCENARIO="$SCEN_ARG"; RANGE_SCENARIOS="$SCEN_ARG"; }
[ -n "$SCENS_ARG" ] && RANGE_SCENARIOS="$(echo "$SCENS_ARG" | tr ',' ' ')"
# one scenario and a list are the same thing: a list of one keeps old builds working
[ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"
RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"   # the first is the "primary" for consumers that still expect one
[ -n "$WEBV_ARG" ] && WEB_VULNS="$WEBV_ARG"
[ -n "$GRACE_ARG" ] && { GRACE_MIN="$GRACE_ARG"; GRACE_TYPED=1; }
[ -n "$PRACTICE_ARG" ] && PRACTICE_MIN="$PRACTICE_ARG"
for kv in ${SETS[@]+"${SETS[@]}"}; do k="${kv%%=*}"; v="${kv#*=}"; k=$(echo "$k" | tr a-z A-Z)
  [ "$k" = GRACE ] && { GRACE_MIN="$v"; GRACE_TYPED=1; continue; }
  case "$k" in ENABLE_*) ;; *) k="ENABLE_$k";; esac
  opt_keys | grep -qx "$k" || { echo "unknown option: $k" >&2; exit 2; }; eval "$k=$(norm "$v")"; done
for kv in ${VALS[@]+"${VALS[@]}"}; do k="${kv%%=*}"; v="${kv#*=}"
  set_keys | grep -qx "$k" || { echo "unknown setting: $k (try --list)" >&2; exit 2; }
  set_valid "$k" "$v" || { echo "bad value for $k: '$v' (allowed: $(set_field "$k" 4))" >&2; exit 2; }
  eval "$k=\"\$v\""; done
# per-plant switches: --plants tier-4:-id,-id  (accumulate into PLANTS_OFF as "tier-4:id tier-4:id")
for spec in ${PLANTS_ARG[@]+"${PLANTS_ARG[@]}"}; do
  scen="${spec%%:*}"; rest="${spec#*:}"
  oldIFS=$IFS; IFS=','; for tok in $rest; do tok="${tok#-}"; [ -n "$tok" ] && PLANTS_OFF="$PLANTS_OFF $scen:$tok"; done; IFS=$oldIFS
done
PLANTS_OFF="$(echo "$PLANTS_OFF" | xargs 2>/dev/null)"

# apply dependencies: every selected scenario's NEEDS switch things on, dependents off with their parent
enforce() {
  local k n c
  for c in $RANGE_SCENARIOS; do
    [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" ] && for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" NEEDS); do eval "$n=1"; done
  done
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
    echo "Setup:     $RANGE_SETUP"; echo "Scenarios: $RANGE_SCENARIOS$([ -n "$WEB_VULNS" ] && echo "   (custom web set)")"
    echo "Options:"
    i=0; for k in $(opt_keys); do i=$((i+1)); printf "  %d) [%s] %s - %s\n" "$i" "$([ "$(getv "$k")" = 1 ] && echo x || echo ' ')" "$(opt_field "$k" 3)" "$(opt_field "$k" 4)"; done
    echo "Settings:"
    echo "  Grace period: ${GRACE_MIN} min   (g)"
    echo "  Practice length: ${PRACTICE_MIN} min   (t)"
    for k in $(set_keys); do printf "     %-18s %s\n" "$k" "$(getv "$k")"; done
    echo "  s) setup   c) scenarios   w) web extras   v) a setting   x) plants in a scenario   p) preset   b) BUILD   q) quit"
    read -r -p "> " a || exit 1
    case "$a" in
      [0-9]*) k=$(opt_keys | sed -n "${a}p"); [ -n "$k" ] && { if [ "$(getv "$k")" = 1 ]; then eval "$k=0"; cascade_off; else eval "$k=1"; enforce; fi; };;
      s) echo "Setups: $(setups | tr '\n' ' ')"; read -r -p "setup: " s; [ -d "$REPO/setups/$s" ] && { RANGE_SETUP="$s"; RANGE_SCENARIOS=$(scenarios "$s" | head -1); RANGE_SCENARIO="$RANGE_SCENARIOS"; }; ;;
      c) echo "Scenarios: $(scenarios "$RANGE_SETUP" | tr '\n' ' ')"; echo "(space-separated list to stack, e.g. tier-4 tier-6)"; read -r -p "scenarios: " c
         ok=1; for one in $c; do [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$one/scenario.env" ] || { echo "  no such scenario: $one" >&2; ok=0; }; done
         [ "$ok" = 1 ] && [ -n "$c" ] && { RANGE_SCENARIOS="$c"; RANGE_SCENARIO="${c%% *}"; enforce; }; ;;
      g) read -r -p "grace period in minutes: " GRACE_MIN; GRACE_TYPED=1;;
      t) read -r -p "practice length in minutes (60 / 120 / 435 / custom): " PRACTICE_MIN;;
      v) echo "Settings: $(set_keys | tr '\n' ' ')"; read -r -p "setting name: " sk; set_keys | grep -qx "$sk" || { echo "  unknown" >&2; continue; }
         echo "  allowed: $(set_field "$sk" 4)"; read -r -p "value: " sv
         if set_valid "$sk" "$sv"; then eval "$sk=\"\$sv\""; else echo "  bad value" >&2; fi; ;;
      x) echo "Scenarios: $RANGE_SCENARIOS"; read -r -p "which scenario: " px
         [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$px/plants.tsv" ] || { echo "  no plants.tsv for $px" >&2; continue; }
         grep -v '^#' "$REPO/setups/$RANGE_SETUP/scenarios/$px/plants.tsv" | awk -F'|' 'NF{printf "     %-22s %-5s %s\n",$1,$2,$3}'
         read -r -p "ids to turn OFF (comma list, empty = none): " pids
         oldIFS=$IFS; IFS=','; for t in $pids; do t="$(echo "$t" | xargs)"; [ -n "$t" ] && PLANTS_OFF="$PLANTS_OFF $px:$t"; done; IFS=$oldIFS
         PLANTS_OFF="$(echo "$PLANTS_OFF" | xargs)"; ;;
      p) echo "Presets: $(cd "$REPO/presets" && ls *.env | sed 's/\.env$//' | tr '\n' ' ')"; read -r -p "preset: " p; [ -f "$REPO/presets/$p.env" ] && { . "$REPO/presets/$p.env"; [ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"; enforce; }; ;;
      b|B|"") return 0;; q|Q) exit 1;;
    esac
  done
}

pick_gui() {
  local out s c keys labels sel list defaults k
  s=$(osascript -e "choose from list {$(setups | sed 's/.*/"&"/' | paste -sd, -)} with title \"Cyber Range\" with prompt \"Setup\" default items {\"$RANGE_SETUP\"}") || exit 1
  [ "$s" = false ] && exit 1; RANGE_SETUP="$s"
  c=$(osascript -e "choose from list {$(scenarios "$s" | sed 's/.*/"&"/' | paste -sd, -)} with title \"Cyber Range\" with prompt \"Scenarios on $s (cmd-click to stack several)\" default items {\"$RANGE_SCENARIO\"} with multiple selections allowed") || exit 1
  [ "$c" = false ] && exit 1; RANGE_SCENARIOS="$(echo "$c" | tr ',' ' ' | xargs)"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
  list=""; defaults=""
  for k in $(opt_keys); do l="$(opt_field "$k" 3)"; list="$list\"$l\","; [ "$(getv "$k")" = 1 ] && defaults="$defaults\"$l\","; done
  sel=$(osascript -e "choose from list {${list%,}} with title \"Cyber Range\" with prompt \"Options (cmd-click to toggle)\" default items {${defaults%,}} with multiple selections allowed and empty selection allowed") || exit 1
  [ "$sel" = false ] && exit 1
  g=$(osascript -e "text returned of (display dialog \"Grace period in minutes before scheduled attacks start\" default answer \"$GRACE_MIN\" with title \"Cyber Range\")") || exit 1
  GRACE_MIN="$g"; GRACE_TYPED=1
  p=$(osascript -e "text returned of (display dialog \"Practice length in minutes (60, 120, 435 for a full day, or custom)\" default answer \"$PRACTICE_MIN\" with title \"Cyber Range\")") || exit 1
  PRACTICE_MIN="$p"
  for k in $(opt_keys); do l="$(opt_field "$k" 3)"; case ", $sel, " in *", $l, "*) eval "$k=1";; *) eval "$k=0";; esac; done
  # re-hit interval only matters when re-hits are on; ask for it then
  if [ "$(getv ENABLE_REHITS)" = 1 ]; then
    r=$(osascript -e "text returned of (display dialog \"Re-hit interval in minutes\" default answer \"$REHIT_MIN\" with title \"Cyber Range\")") || exit 1
    set_valid REHIT_MIN "$r" && REHIT_MIN="$r"
  fi
  cascade_off; enforce
}

enforce
if [ "$YES" = 0 ] && [ -z "$PRESET" ] && [ "$LAST" = 0 ] && [ -z "$SETUP_ARG$SCEN_ARG$SCENS_ARG" ] && [ ${#SETS[@]} -eq 0 ] && [ ${#VALS[@]} -eq 0 ] && [ ${#PLANTS_ARG[@]} -eq 0 ]; then
  if [ "$MODE" = gui ]; then pick_gui; else pick_tui; fi
fi
cascade_off; enforce
case "$GRACE_MIN" in ""|*[!0-9]*) echo "grace period must be a whole number of minutes" >&2; exit 2;; esac
for k in $(set_keys); do set_valid "$k" "$(getv "$k")" || { echo "bad value for $k: '$(getv "$k")' (allowed: $(set_field "$k" 4))" >&2; exit 2; }; done
# the selection file is sourced later by bash and zsh: allow plain names only
case "$RANGE_SETUP$RANGE_SCENARIOS" in *[!A-Za-z0-9_\ -]*) echo "setup and scenario names: letters, digits, - and _ only" >&2; exit 2;; esac
case "$PLANTS_OFF" in *[!A-Za-z0-9_:\ -]*) echo "plant ids: letters, digits, - _ and : only" >&2; exit 2;; esac
case "$WEB_VULNS" in *[!a-z0-9_,]*) echo "web plugin list: names separated by commas (for example sqli,xss)" >&2; exit 2;; esac
[ -f "$REPO/setups/$RANGE_SETUP/setup.env" ] || { echo "unknown setup: $RANGE_SETUP" >&2; exit 2; }
for c in $RANGE_SCENARIOS; do
  [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" ] || { echo "unknown scenario '$c' for $RANGE_SETUP" >&2; exit 2; }
done
# practice length (what the team gets to practise; prunes the runsheet past it)
case "$PRACTICE_MIN" in ""|*[!0-9]*|0) echo "practice length must be a whole number of minutes (60 / 120 / 435 for a full day, or custom)" >&2; exit 2;; esac
# per-scenario grace suggestion and time limit: the suggestion is the maximum
# GRACE_REC_MIN of the selected scenarios, the limit the maximum TIME_LIMIT_MIN
# (a stack runs as long as its longest scenario, so a short tier must not cap it)
REC_GRACE=""; LIMIT_MIN=""
for c in $RANGE_SCENARIOS; do
  se="$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env"
  g="$(meta "$se" GRACE_REC_MIN)"; l="$(meta "$se" TIME_LIMIT_MIN)"
  case "$g" in ''|*[!0-9]*) ;; *) { [ -z "$REC_GRACE" ] || [ "$g" -gt "$REC_GRACE" ]; } && REC_GRACE="$g";; esac
  case "$l" in ''|*[!0-9]*) ;; *) { [ -z "$LIMIT_MIN" ] || [ "$l" -gt "$LIMIT_MIN" ]; } && LIMIT_MIN="$l";; esac
done
if [ "$(getv ENABLE_ATTACKS)" = 1 ] && [ "$GRACE_TYPED" = 0 ] && [ -n "$REC_GRACE" ] && [ "$REC_GRACE" -gt "$GRACE_MIN" ]; then
  echo "note: applying the scenarios' suggested grace period: ${GRACE_MIN} -> ${REC_GRACE} min (override with --grace or the menu)"
  GRACE_MIN="$REC_GRACE"
fi
# the practice length is the real clock: attacks that start after it never run
if [ "$(getv ENABLE_ATTACKS)" = 1 ]; then
  if [ "$GRACE_MIN" -gt "$PRACTICE_MIN" ]; then
    echo "grace period ${GRACE_MIN} min is longer than the practice length (${PRACTICE_MIN} min): scheduled attacks would never start" >&2; exit 2
  fi
  [ "$GRACE_MIN" -eq "$PRACTICE_MIN" ] && echo "warning: grace period equals the practice length (${PRACTICE_MIN} min) -- no attacks will occur"
fi
if [ "$(getv ENABLE_REHITS)" = 1 ] && [ "$(getv REHIT_MIN)" -ge "$PRACTICE_MIN" ] 2>/dev/null; then
  echo "warning: re-hit interval ($(getv REHIT_MIN) min) is not shorter than the practice length (${PRACTICE_MIN} min) -- no hit will repeat"
fi
[ -n "$LIMIT_MIN" ] && [ "$PRACTICE_MIN" -gt "$LIMIT_MIN" ] && echo "note: practice length (${PRACTICE_MIN} min) is longer than the selected scenarios' designed limit (${LIMIT_MIN} min)"
if [ "$(getv ENABLE_ATTACKS)" = 1 ] && [ -n "$LIMIT_MIN" ]; then
  if [ "$GRACE_MIN" -gt "$LIMIT_MIN" ]; then
    echo "grace period ${GRACE_MIN} min is longer than the selected scenarios' time limit (${LIMIT_MIN} min): scheduled attacks would never start inside the event" >&2
    exit 2
  fi
  [ "$GRACE_MIN" -eq "$LIMIT_MIN" ] && echo "warning: grace period equals the time limit (${LIMIT_MIN} min) -- no attacks will occur during the event"
fi
# union the selected scenarios' Caldera adversaries, in order, de-duplicated
CADV_UNION=""
for c in $RANGE_SCENARIOS; do
  a="$(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" CALDERA_ADVERSARIES)"
  oldIFS=$IFS; IFS=','; for one in $a; do one="$(echo "$one" | xargs)"; [ -n "$one" ] && case ",$CADV_UNION," in *",$one,"*) ;; *) CADV_UNION="${CADV_UNION:+$CADV_UNION,}$one";; esac; done; IFS=$oldIFS
done
[ -z "$CALDERA_ADVERSARIES" ] && CALDERA_ADVERSARIES="$CADV_UNION"
# destructive builds: show the hits that can fire and make the organizer confirm BEFORE saving
if [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ]; then
  echo; echo "DESTRUCTIVE RED is ON. Hits that can fire this build (door open -> scored service down):"
  for c in $RANGE_SCENARIOS; do
    pf="$REPO/setups/$RANGE_SETUP/scenarios/$c/plants.tsv"; [ -f "$pf" ] || continue
    grep -v '^#' "$pf" | awk -F'|' -v L="$(getv ENABLE_LOCKOUT)" -v D="$(getv ENABLE_DESTRUCTIVE)" -v off=" $PLANTS_OFF " -v sc="$c" '
      $2=="hit"{ need=$6; on=1;
        if(need ~ /ENABLE_LOCKOUT/ && L!=1) on=0;
        if(need ~ /ENABLE_DESTRUCTIVE/ && D!=1) on=0;
        if(index(off, " " sc ":" $1 " ")>0) on=0;
        if(on) printf "   %-10s %-20s %s\n", sc, $1, $3 }'
  done
  if [ "$YES" = 0 ]; then
    read -r -p "Type 'yes' to build with destructive red: " ans
    [ "$ans" = yes ] || { echo "aborted; nothing saved" >&2; exit 1; }
  fi
fi
{
  echo "# written by scripts/range-select.sh $(date '+%F %T')"
  echo "RANGE_SETUP=$RANGE_SETUP"
  echo "RANGE_SCENARIO=$RANGE_SCENARIO"
  echo "RANGE_SCENARIOS=\"$RANGE_SCENARIOS\""
  echo "WEB_VULNS=$WEB_VULNS"; echo "GRACE_MIN=$GRACE_MIN"; echo "GRACE_TYPED=$GRACE_TYPED"; echo "PRACTICE_MIN=$PRACTICE_MIN"
  echo "PLANTS_OFF=\"$PLANTS_OFF\""
  echo "CALDERA_ADVERSARIES=\"$CALDERA_ADVERSARIES\""
  for k in $(opt_keys); do echo "$k=$(getv "$k")"; done
  for k in $(set_keys); do echo "$k=\"$(getv "$k")\""; done
} > "$SEL"
echo "Selection: setup=$RANGE_SETUP scenarios=\"$RANGE_SCENARIOS\""
printf "  %-24s %s\n" "Grace period" "${GRACE_MIN} min"
printf "  %-24s %s\n" "Practice length" "${PRACTICE_MIN} min"
printf "  %-24s %s\n" "Web extras" "$([ -n "$WEB_VULNS" ] && echo custom || echo "scenario default")"
[ -n "$PLANTS_OFF" ] && printf "  %-24s %s\n" "Plants off" "$PLANTS_OFF"
for k in $(opt_keys); do printf "  %-24s %s\n" "$(opt_field "$k" 3)" "$([ "$(getv "$k")" = 1 ] && echo on || echo off)"; done
for k in $(set_keys); do printf "  %-24s %s\n" "$k" "$(getv "$k")"; done
