#!/usr/bin/env bash
# Choose what to build: setup (topology), scenario, and on/off options.
# Writes .range-selection.env, which range-up.sh and provision-range.sh read.
#
#   range-select.sh                 menu in the terminal (arrow keys; needs a real terminal)
#   range-select.sh --gui           one page in your browser (use this from a Shortcut)
#   range-select.sh --dialogs       plain macOS dialogs (macOS only; --gui works everywhere)
#   range-select.sh --check ...     print the resulting choices and checks; save nothing (used by --gui)
#   range-select.sh --preset NAME   load presets/NAME.env without asking
#   range-select.sh --last          reuse the previous selection without asking
#   range-select.sh --setup S --scenario C --set ENABLE_VPN=off --yes
#   range-select.sh --grace 30      minutes after the build before scheduled attacks start
#   range-select.sh --practice 60   practice length in minutes (shorter than the scenarios = condensed; see SCHEDULE_FIT)
#   range-select.sh --web-vulns sqli,xss   override the scenario's web plugins (or "none")
#   range-select.sh --save-preset NAME [--preset-desc TEXT]   save the choices as your own preset (presets/local/NAME.env)
#   range-select.sh --delete-preset NAME                    remove one of your own presets
#   range-select.sh --list          show setups, scenarios, options, presets
#   Scenarios can be given as their number: --scenarios 6,7 means tier-6 and tier-7.
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SEL="$REPO/.range-selection.env"
REG="$REPO/scripts/range-options.tsv"
SREG="$REPO/scripts/range-settings.tsv"   # values that are not on/off

MODE=tui; SAVE_PRESET=""; PRESET_DESC_ARG=""; DELETE_PRESET=""; PRESET_TABLE=0; PRESET_WRITE=0; CHECK=0; PRESET=""; LAST=0; YES=0; SETS=(); SETUP_ARG=""; SCEN_ARG=""; SCENS_ARG=""; LIST=0; WEBV_ARG=""; WEB_VULNS=""; GRACE_ARG=""; PRACTICE_ARG=""; VALS=(); PLANTS_ARG=()
while [ $# -gt 0 ]; do
  case "$1" in
    --gui) MODE=gui;; --dialogs) MODE=dialogs;; --tui) MODE=tui;; --check) CHECK=1;; --yes|-y) YES=1;; --last) LAST=1;; --list) LIST=1;;
    --preset) PRESET="$2"; shift;;
    --preset-table) PRESET_TABLE=1;; --write) PRESET_WRITE=1;;
    --save-preset) SAVE_PRESET="$2"; shift;; --preset-desc) PRESET_DESC_ARG="$2"; shift;; --delete-preset) DELETE_PRESET="$2"; shift;; --setup) SETUP_ARG="$2"; shift;; --scenario) SCEN_ARG="$2"; shift;;
    --scenarios) SCENS_ARG="$2"; shift;;                 # mix and match: "tier-6 tier-7" or tier-6,tier-7
    --set) SETS+=("$2"); shift;;
    --value) VALS+=("$2"); shift;;                       # a setting: --value REHIT_MIN=20
    --plants) PLANTS_ARG+=("$2"); shift;;                # per-plant: --plants tier-6:-leaver-bomb,-leaver-fs-hit
    --web-vulns) WEBV_ARG="$2"; shift;;
    --grace) GRACE_ARG="$2"; shift;;
    --practice) PRACTICE_ARG="$2"; shift;;
    -h|--help) sed -n 2,14p "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 2;;
  esac; shift
done

# The registries are read once into arrays, so the helpers below cost no process
# (the menus call them dozens of times per keystroke; the old grep|awk pipelines
# made a redraw take seconds).
OPT_K=(); OPT_ROW=(); SET_K=(); SET_ROW=()
while IFS= read -r _l; do case "$_l" in ''|'#'*) continue;; esac; OPT_ROW+=("$_l"); OPT_K+=("${_l%%|*}"); done < "$REG"
if [ -f "$SREG" ]; then while IFS= read -r _l; do case "$_l" in ''|'#'*) continue;; esac; SET_ROW+=("$_l"); SET_K+=("${_l%%|*}"); done < "$SREG"; fi
unset _l
opt_rows() { printf '%s\n' "${OPT_ROW[@]}"; }
opt_keys() { printf '%s\n' "${OPT_K[@]}"; }
set_rows() { [ ${#SET_ROW[@]} -gt 0 ] && printf '%s\n' "${SET_ROW[@]}"; return 0; }
set_keys() { [ ${#SET_K[@]} -gt 0 ] && printf '%s\n' "${SET_K[@]}"; return 0; }
# field N (1-based) of the row whose key is $4... sets REPLY without a subshell
_field() { # keys-array rows-array key field
  local i n r F oldifs="$IFS"; eval "n=\${#$1[@]}"
  for ((i=0; i<n; i++)); do
    eval "[ \"\${$1[$i]}\" = \"\$3\" ]" || continue
    eval "r=\"\${$2[$i]}\""; IFS='|'; F=($r); IFS="$oldifs"
    REPLY="${F[$(($4 - 1))]:-}"; return 0
  done
  REPLY=""; return 0
}
opt_field() { _field OPT_K OPT_ROW "$1" "$2"; printf '%s\n' "$REPLY"; }
set_field() { _field SET_K SET_ROW "$1" "$2"; printf '%s\n' "$REPLY"; }
getv() { eval "echo \${$1:-}"; }
# Presets: the ones shipped in presets/, and your own in presets/local/ (not tracked by git).
PRESET_LOCAL="$REPO/presets/local"
preset_file() { # NAME -> path of its file (yours first), empty if there is none
  if [ -f "$PRESET_LOCAL/$1.env" ]; then echo "$PRESET_LOCAL/$1.env"; elif [ -f "$REPO/presets/$1.env" ]; then echo "$REPO/presets/$1.env"; fi
}
preset_name_ok() { case "$1" in ''|*[!A-Za-z0-9_-]*) return 1;; esac; [ ${#1} -le 40 ]; }
# a scenario given as its number (4) or as a name (tier-6) means the same thing
scen_id() { case "$1" in [0-9]|[0-9][0-9]) echo "tier-$1";; *) echo "$1";; esac; }
scen_ids() { local w out=""; for w in $1; do out="${out:+$out }$(scen_id "$w")"; done; echo "$out"; }
norm() { case "$1" in on|1|true|yes) echo 1;; *) echo 0;; esac; }

spec_words() { # a registry "allowed" spec in plain words, for prompts, hints and errors
  case "$1" in
    ip) echo "an IPv4 address, like 192.168.50.10";;
    url) echo "a web address starting http:// or https://";;
    int) echo "a whole number";;
    int:*) echo "a whole number from ${1#int:}" | sed 's/-/ to /';;
    file) echo "the name of a file in the runsheets folder";;
    teams) echo "players:network for each team, comma separated (network full, standard or mini), like 4:mini,4:mini; empty = one full team; at most $(max_blue_teams) teams (an intentional safety net, see blue-teams-max.env)";;
    kali) echo "a whole number from 0 to $(max_kali) (an intentional safety net, see kali-max.env)";;
    "") echo "any text";;
    *) echo "one of: $1" | sed 's/,/, /g';;
  esac
}
# "bad value for X" in words: the setting's label, what was given, what it takes
bad_value() { # key value
  echo "$(set_field "$1" 3) ($1): '$2' is not accepted; it takes $(spec_words "$(set_field "$1" 4)")"
}
# validate a setting value against its "allowed" spec:
#   int | int:lo-hi | a,b,c | file | ip | url | "" (anything)
# Values end up inside the saved selection file, which bash sources later, so ip
# and url only admit characters that cannot break out of a quoted string.
# The cap on Blue teams: one file, blue-teams-max.env, read here, by Terraform and by the docs (an intentional safety net).
max_blue_teams() { sed -n 's/^MAX_BLUE_TEAMS=\([0-9]*\).*/\1/p' "$REPO/blue-teams-max.env" | head -1; }
max_kali() { sed -n 's/^MAX_KALI=\([0-9]*\).*/\1/p' "$REPO/kali-max.env" | head -1; }
set_valid() { local k=$1 v=$2 spec; spec="$(set_field "$k" 4)"
  case "$spec" in
    "" ) return 0;;
    ip) [ -z "$v" ] && return 0; printf '%s' "$v" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$';;
    url) [ -z "$v" ] && return 0; printf '%s' "$v" | grep -Eq '^https?://[A-Za-z0-9._~:/?&=%@+,#-]+$';;
    file) [ -z "$v" ] && return 0; [ -f "$REPO/setups/${RANGE_SETUP:-acme}/runsheets/$v.tsv" ] && return 0; return 1;;
    teams) [ -z "$v" ] && return 0
           printf '%s' "$v" | grep -Eq '^(([1-9]|[1-5][0-9]|60):(full|standard|mini))(,([1-9]|[1-5][0-9]|60):(full|standard|mini))*$' || return 1
           [ "$(( $(printf '%s' "$v" | tr -cd ',' | wc -c) + 1 ))" -le "$(max_blue_teams)" ];;
    kali) case "$v" in ''|*[!0-9]*) return 1;; esac; [ "$v" -le "$(max_kali)" ];;
    int) case "$v" in ''|*[!0-9]*) return 1;; *) return 0;; esac;;
    int:*) [ -z "$v" ] && [ -z "$(set_field "$k" 2)" ] && return 0   # a setting whose default is empty may stay empty
           case "$v" in ''|*[!0-9]*) return 1;; esac
           local lo="${spec#int:}"; local hi="${lo#*-}"; lo="${lo%-*}"
           [ "$v" -ge "$lo" ] && [ "$v" -le "$hi" ];;
    *) case ",$spec," in *",$v,"*) return 0;; *) return 1;; esac;;
  esac
}

# A setting's value can already be configured in scripts/range.env (or
# provision/range.env), such as the Security Onion manager address. Read it from
# there so nobody has to type it again. First file that sets it wins.
config_value() { # KEY -> value (empty if unset)
  local f v
  for f in "$REPO/scripts/range.env" "$REPO/provision/range.env"; do
    [ -f "$f" ] || continue
    v="$(sed -n "s/^$1=//p" "$f" | head -1 | sed -e 's/[[:space:]]*#.*$//' -e 's/^"//' -e 's/"$//')"
    [ -n "$v" ] && { printf '%s' "$v"; return; }
  done
}
fill_config_defaults() { # fill every still-empty setting from range.env
  local k v
  for k in $(set_keys); do
    [ -z "$(getv "$k")" ] || continue
    v="$(config_value "$k")"; [ -n "$v" ] && set_valid "$k" "$v" && eval "$k=\"\$v\""
  done
}

setups() { for f in "$REPO"/setups/*/setup.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
# baseline first, then tier-1, tier-2 ... tier-10 in number order
scenarios() { for f in "$REPO/setups/$1"/scenarios/*/scenario.env; do [ -f "$f" ] && basename "$(dirname "$f")"; done |
  awk '{ n=$0; sub(/^tier-/,"",n); printf "%d %s\n", (n ~ /^[0-9]+$/ ? n : -1), $0 }' | sort -n | cut -d' ' -f2; }
meta() { ( . "$1"; eval "echo \"\${$2:-}\"" ); }

if [ "$LIST" = 1 ]; then
  echo "Setups and scenarios:"
  for s in $(setups); do
    echo "  $s - $(meta "$REPO/setups/$s/setup.env" SETUP_DESC)"
    for c in $(scenarios "$s"); do echo "      $c - $(meta "$REPO/setups/$s/scenarios/$c/scenario.env" SCENARIO_ABOUT)"; done
  done
  echo "Options:"; opt_rows | awk -F'|' '{printf "  %-18s default %s  %s\n",$1,$2,$4}'
  echo "Settings:"; set_rows | awk -F'|' '{printf "  %-18s default %-8s %s\n",$1,($2==""?"(none)":$2),$3}'
  echo "Presets:"; for p in "$REPO"/presets/*.env "$PRESET_LOCAL"/*.env; do [ -f "$p" ] && echo "  $(basename "$p" .env)$([ "$(dirname "$p")" = "$PRESET_LOCAL" ] && echo " (yours)") - $(meta "$p" PRESET_DESC)"; done
  echo "Runsheets:"; for r in "$REPO"/setups/*/runsheets/*.tsv; do [ -f "$r" ] && echo "  $(basename "$r" .tsv)"; done
  exit 0
fi

if [ -n "$DELETE_PRESET" ]; then
  preset_name_ok "$DELETE_PRESET" && [ -f "$PRESET_LOCAL/$DELETE_PRESET.env" ] || { echo "no preset of yours called: $DELETE_PRESET" >&2; exit 2; }
  rm -f "$PRESET_LOCAL/$DELETE_PRESET.env"; echo "deleted preset $DELETE_PRESET"; exit 0
fi
# defaults, then previous selection (if --last or interactive), then preset, then flags
RANGE_SETUP=acme; RANGE_SCENARIO=baseline; RANGE_SCENARIOS=""; GRACE_MIN=10; GRACE_TYPED=0; PRACTICE_MIN=120; PLANTS_OFF=""; CALDERA_ADVERSARIES=""
for k in $(opt_keys); do eval "$k=$(opt_field "$k" 2)"; done
for k in $(set_keys); do eval "$k=\"\$(set_field "$k" 2)\""; done
fill_config_defaults
[ -f "$SEL" ] && { [ "$LAST" = 1 ] || [ -z "$PRESET$SETUP_ARG" ]; } && . "$SEL"
if [ -n "$PRESET" ]; then
  [ -n "$(preset_file "$PRESET")" ] || { echo "no such preset: $PRESET (try --list)" >&2; exit 2; }
  . "$(preset_file "$PRESET")"
fi
fill_config_defaults   # a saved selection or preset may leave a configured value empty
[ -n "$SETUP_ARG" ] && RANGE_SETUP="$SETUP_ARG"
[ -n "$SCEN_ARG" ] && { SCEN_ARG="$(scen_id "$SCEN_ARG")"; RANGE_SCENARIO="$SCEN_ARG"; RANGE_SCENARIOS="$SCEN_ARG"; }
[ -n "$SCENS_ARG" ] && RANGE_SCENARIOS="$(scen_ids "$(echo "$SCENS_ARG" | tr ',' ' ')")"
# one scenario and a list are the same thing: a list of one keeps old builds working
[ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"
RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"   # the first is the "primary" for consumers that still expect one
[ -n "$WEBV_ARG" ] && WEB_VULNS="$WEBV_ARG"
[ -n "$GRACE_ARG" ] && { GRACE_MIN="$GRACE_ARG"; GRACE_TYPED=1; }
[ -n "$PRACTICE_ARG" ] && PRACTICE_MIN="$PRACTICE_ARG"
for kv in ${SETS[@]+"${SETS[@]}"}; do k="${kv%%=*}"; v="${kv#*=}"; k=$(echo "$k" | tr a-z A-Z)
  [ "$k" = GRACE ] && { GRACE_MIN="$v"; GRACE_TYPED=1; continue; }
  case "$k" in ENABLE_*) ;; *) k="ENABLE_$k";; esac
  # a red workload set on the command line wins over a saved mode: work the mode out again
  case "$k" in ENABLE_CALDERA|ENABLE_BEACONS|ENABLE_ATTACKS) RED_MODE="";; esac
  opt_keys | grep -qx "$k" || { echo "unknown option: $k" >&2; exit 2; }; eval "$k=$(norm "$v")"; done
for kv in ${VALS[@]+"${VALS[@]}"}; do k="${kv%%=*}"; v="${kv#*=}"
  set_keys | grep -qx "$k" || { echo "unknown setting: $k (try --list)" >&2; exit 2; }
  set_valid "$k" "$v" || { echo "$(bad_value "$k" "$v")" >&2; exit 2; }
  case "$k" in HD_AUTO_*) [ -z "$(printf '%s\n' "${VALS[@]}" | grep '^GOLD_MODE=')" ] && GOLD_MODE="";; esac
  eval "$k=\"\$v\""; done
# per-plant switches: --plants tier-6:-id,-id  (accumulate into PLANTS_OFF as "tier-6:id tier-6:id")
for spec in ${PLANTS_ARG[@]+"${PLANTS_ARG[@]}"}; do
  scen="${spec%%:*}"; rest="${spec#*:}"
  oldIFS=$IFS; IFS=','; for tok in $rest; do tok="${tok#-}"; [ -n "$tok" ] && PLANTS_OFF="$PLANTS_OFF $scen:$tok"; done; IFS=$oldIFS
done
PLANTS_OFF="$(echo "$PLANTS_OFF" | xargs 2>/dev/null)"

# Who runs red and gold. RED_MODE / GOLD_MODE sit over the switches that do
# the work; an empty mode (an older selection or preset) is worked out from them.
#   red workloads:  ENABLE_CALDERA (the server), ENABLE_BEACONS (footholds),
#                   ENABLE_ATTACKS (the timer), RED_TIMED_HITS (runsheet hits
#                   on the clock). Lateral spread is red behaviour.
#   gold workloads: HD_AUTO_RECOVERY, HD_AUTO_APPLY, HD_AUTO_REPLY
derive_modes() {
  if [ -z "${RED_MODE:-}" ]; then
    if [ "$(getv ENABLE_CALDERA)" != 1 ]; then RED_MODE=manual
    elif [ "$(getv ENABLE_ATTACKS)$(getv ENABLE_BEACONS)" = 11 ]; then RED_MODE=auto; else RED_MODE=mixed; fi
  fi
  if [ -z "${GOLD_MODE:-}" ]; then
    case "$(getv HD_AUTO_RECOVERY)$(getv HD_AUTO_APPLY)$(getv HD_AUTO_REPLY)" in
      111) GOLD_MODE=auto;; 000) GOLD_MODE=manual;; *) GOLD_MODE=mixed;; esac
  fi
}
apply_modes() {
  derive_modes
  case "$RED_MODE" in
    auto) ENABLE_CALDERA=1; ENABLE_BEACONS=1; ENABLE_ATTACKS=1; RED_TIMED_HITS=1;;
    mixed) ENABLE_CALDERA=1;;
    manual) ENABLE_BEACONS=0; ENABLE_ATTACKS=0; ENABLE_LATERAL=0; RED_TIMED_HITS=0;;
  esac
  case "$GOLD_MODE" in
    auto) HD_AUTO_RECOVERY=1; HD_AUTO_APPLY=1; HD_AUTO_REPLY=1;;
    manual) HD_AUTO_RECOVERY=0; HD_AUTO_APPLY=0; HD_AUTO_REPLY=0;;
  esac
}

# apply dependencies: the red/gold mode first, then every selected scenario's
# NEEDS (which win), then each option's own needs
enforce() {
  local k n c
  apply_modes
  for c in $RANGE_SCENARIOS; do
    [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" ] && for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" NEEDS); do eval "$n=1"; done
  done
  # a scenario with Windows plants cannot be built without the Windows boxes
  for c in $RANGE_SCENARIOS; do
    ls "$REPO/setups/$RANGE_SETUP/scenarios/$c/windows/"*.ps1 >/dev/null 2>&1 && ENABLE_WINDOWS=1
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

NL=$'\n'
# one-line cost estimate for what is chosen right now (scripts/range-cost.sh; nothing saved needed)
cost_line() {
  RANGE_COST_ENV=1 PRACTICE_MIN="$PRACTICE_MIN" ENABLE_KALI="$(getv ENABLE_KALI)" KALI_COUNT="$(getv KALI_COUNT)" KALI_TYPE="$(getv KALI_TYPE)" ENABLE_SCORING="$(getv ENABLE_SCORING)" \
    ENABLE_WINDOWS="$(getv ENABLE_WINDOWS)" BLUE_TEAMS="$(getv BLUE_TEAMS)" ENABLE_CALDERA="$(getv ENABLE_CALDERA)" ENABLE_DESTRUCTIVE="$(getv ENABLE_DESTRUCTIVE)" \
    "$REPO/scripts/range-cost.sh" --brief 2>/dev/null
}
. "$REPO/scripts/range-timing.sh"

# back to the defaults (not the saved selection), keeping the chosen setup
reset_defaults() {
  local k
  RANGE_SCENARIO=baseline; RANGE_SCENARIOS=""; GRACE_MIN=10; GRACE_TYPED=0; PRACTICE_MIN=120
  PLANTS_OFF=""; CALDERA_ADVERSARIES=""; WEB_VULNS=""
  for k in $(opt_keys); do eval "$k=$(opt_field "$k" 2)"; done
  for k in $(set_keys); do eval "$k=\"\$(set_field "$k" 2)\""; done
  fill_config_defaults
}

# 75 -> "1 h 15 min", 60 -> "1 h", 45 -> "45 min"
fmt_min() { if [ "$1" -lt 60 ]; then echo "$1 min"; elif [ $(( $1 % 60 )) = 0 ]; then echo "$(( $1 / 60 )) h"; else echo "$(( $1 / 60 )) h $(( $1 % 60 )) min"; fi; }
tempo_pct() { case "$1" in 1) echo 150;; 2) echo 125;; 3) echo 100;; 4) echo 80;; 5) echo 65;; *) echo 100;; esac; }

# Read-only checks on the current choices, usable live by the menus. Sets:
#   D_ERR (blocks a build), D_WARN, D_NOTE  - newline-separated plain sentences
#   EFF_GRACE (the grace that will be used), REC_GRACE, LIMIT_MIN, TEMPO_PCT,
#   CADV_UNION, N_ADV, ATTACK_IV (rotation interval preview, minutes),
#   CONDENSED (1 when the practice is shorter than the scenarios and
#   SCHEDULE_FIT=fit: the runsheet is squeezed and red runs one level easier)
diagnose() {
  D_ERR=""; D_WARN=""; D_NOTE=""; EFF_GRACE="$GRACE_MIN"; REC_GRACE=""; LIMIT_MIN=""
  TEMPO_PCT=100; CADV_UNION=""; N_ADV=0; ATTACK_IV=""; LEVEL_AVG="?"; CONDENSED=0
  local c se g l a n one d tsum=0 tn=0 dsum=0 attacks base levels="" factor
  attacks="$(getv ENABLE_ATTACKS)"
  d_add() { eval "$1=\"\${$1:+\$$1\$NL}\$2\""; }
  case "$GRACE_MIN" in ""|*[!0-9]*) d_add D_ERR "grace period must be a whole number of minutes"; return 0;; esac
  case "$PRACTICE_MIN" in ""|*[!0-9]*|0) d_add D_ERR "practice length must be a whole number of minutes (60 / 120 / 435 for a full day, or custom)"; return 0;; esac
  if [ "$(getv ENABLE_SPECTATOR)" = 1 ]; then
    if [ "$(getv ENABLE_SPECTATOR_DELAY)" = 0 ]; then
      d_add D_WARN "the public spectator page is LIVE (no delay): Red and Blue players can open it too and watch the range in real time"
    else
      d_add D_NOTE "public spectator page: delayed ${SPECTATOR_DELAY_SEC:-300} s"
    fi
    case "$(getv BOX_BROKENNESS)" in light|medium|heavy) d_add D_NOTE "box brokenness: $(getv BOX_BROKENNESS) (ordinary admin snags on every Blue Linux box; answer key in docs/organizers/answer-keys.md)";; esac
    if [ "$(getv ENABLE_COACH)" = 1 ]; then
      [ "$(getv ENABLE_COACH_DELAY)" = 0 ] && d_add D_NOTE "coach views: LIVE, read-only" || d_add D_NOTE "coach views: delayed ${SPECTATOR_DELAY_SEC:-300} s, read-only"
      [ "$(getv ENABLE_COACH_INTERACTIVE)" = 1 ] && d_add D_WARN "interactive coaching is ON: coaches can type into players' terminals and sites, live (always, whatever the coach delay says), logged, and Blue is told"
    fi
  fi
  # grace suggestion = the maximum GRACE_REC_MIN of the selection; limit = the maximum
  # TIME_LIMIT_MIN (a stack runs as long as its longest scenario)
  for c in $RANGE_SCENARIOS; do
    se="$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env"; [ -f "$se" ] || continue
    # one subshell per scenario: grace suggestion | limit | difficulty | adversaries
    IFS='|' read -r g l d a <<SCEN_VARS
$( . "$se"; echo "${GRACE_REC_MIN:-}|${TIME_LIMIT_MIN:-}|${DIFFICULTY:-}|${CALDERA_ADVERSARIES:-}" )
SCEN_VARS
    case "$g" in ''|*[!0-9]*) ;; *) { [ -z "$REC_GRACE" ] || [ "$g" -gt "$REC_GRACE" ]; } && REC_GRACE="$g";; esac
    case "$l" in ''|*[!0-9]*) ;; *) { [ -z "$LIMIT_MIN" ] || [ "$l" -gt "$LIMIT_MIN" ]; } && LIMIT_MIN="$l";; esac
    case "$d" in [1-5]) levels="$levels $d";; esac
    oldIFS=$IFS; IFS=','; for one in $a; do one="${one#"${one%%[![:space:]]*}"}"; one="${one%"${one##*[![:space:]]}"}"; [ -n "$one" ] && case ",$CADV_UNION," in *",$one,"*) ;; *) CADV_UNION="${CADV_UNION:+$CADV_UNION,}$one";; esac; done; IFS=$oldIFS
  done
  # Condensed: the practice is shorter than the scenarios were written for. With
  # SCHEDULE_FIT=fit every timed event still happens, closer together, so red is
  # dropped one level (min 1) to keep the pace survivable.
  if [ -n "$LIMIT_MIN" ] && [ "$PRACTICE_MIN" -lt "$LIMIT_MIN" ] && [ "$(getv SCHEDULE_FIT)" != cut ]; then
    CONDENSED=1
    factor="$(awk -v l="$LIMIT_MIN" -v p="$PRACTICE_MIN" 'BEGIN{f=l/(p*0.9); printf (f<10?"%.1f":"%.0f"), f}')"
    # the suggested grace shrinks with the schedule (never under 5 min)
    if [ -n "$REC_GRACE" ]; then
      g=$(( REC_GRACE * PRACTICE_MIN / LIMIT_MIN )); [ "$g" -lt 5 ] && g=5; [ "$g" -lt "$REC_GRACE" ] && REC_GRACE="$g"
    fi
    d_add D_NOTE "condensed version: the scenarios are written for $(fmt_min "$LIMIT_MIN"); in $(fmt_min "$PRACTICE_MIN") their timed events happen about ${factor}x sooner$([ "${DIFFICULTY:-auto}" = auto ] && echo " and red runs one level easier") (to drop the late events instead, choose Cut short under Timing)"
  fi
  for d in $levels; do
    [ "$CONDENSED" = 1 ] && [ "$d" -gt 1 ] && d=$((d-1))
    tsum=$(( tsum + $(tempo_pct "$d") )); dsum=$(( dsum + d )); tn=$((tn+1))
  done
  # red tempo: difficulty 1 (easy) .. 5 (hard) -> % of the base attack interval; stacks average; DIFFICULTY overrides
  if [ "${DIFFICULTY:-auto}" != auto ]; then TEMPO_PCT="$(tempo_pct "$DIFFICULTY")"
  elif [ "$tn" -gt 0 ]; then TEMPO_PCT=$(( tsum / tn )); fi
  [ "$tn" -gt 0 ] && LEVEL_AVG="$(awk -v s="$dsum" -v n="$tn" 'BEGIN{printf "%.1f", s/n}')"
  # Grace nobody typed ("Suggested" in the menus) follows the scenarios'
  # suggestion, and never takes more than a quarter of the practice (min 5).
  # A typed grace is kept as typed and only checked.
  if [ "$GRACE_TYPED" = 0 ]; then
    g="${REC_GRACE:-10}"; [ "$g" -gt $(( PRACTICE_MIN / 4 )) ] && g=$(( PRACTICE_MIN / 4 )); [ "$g" -lt 5 ] && g=5
    REC_GRACE="$g"
  fi
  if [ "$attacks" = 1 ] && [ "$GRACE_TYPED" = 0 ] && [ "$REC_GRACE" != "$GRACE_MIN" ]; then
    EFF_GRACE="$REC_GRACE"
  fi
  # the practice length is the real clock: attacks that start after it never run
  if [ "$attacks" = 1 ]; then
    if [ "$EFF_GRACE" -gt "$PRACTICE_MIN" ]; then
      d_add D_ERR "grace period ${EFF_GRACE} min is longer than the practice length (${PRACTICE_MIN} min): scheduled attacks would never start"
    elif [ "$EFF_GRACE" -eq "$PRACTICE_MIN" ]; then
      d_add D_WARN "grace period equals the practice length (${PRACTICE_MIN} min) -- no attacks will occur"
    fi
  fi
  if [ "$(getv ENABLE_REHITS)" = 1 ] && [ "$(getv REHIT_MIN)" -ge "$PRACTICE_MIN" ] 2>/dev/null; then
    d_add D_WARN "re-hit interval ($(getv REHIT_MIN) min) is not shorter than the practice length (${PRACTICE_MIN} min) -- no hit will repeat"
  fi
  [ "$CONDENSED" = 0 ] && [ -n "$LIMIT_MIN" ] && [ "$PRACTICE_MIN" -lt "$LIMIT_MIN" ] && d_add D_NOTE "cut short: events after $(fmt_min "$PRACTICE_MIN") are dropped (the scenarios run to $(fmt_min "$LIMIT_MIN"))"
  [ -n "$LIMIT_MIN" ] && [ "$PRACTICE_MIN" -gt "$LIMIT_MIN" ] && d_add D_NOTE "the scenarios' timed events end by $(fmt_min "$LIMIT_MIN"); the rest of the $(fmt_min "$PRACTICE_MIN") practice has no new events"
  if [ "$attacks" = 1 ] && [ -n "$LIMIT_MIN" ]; then
    if [ "$EFF_GRACE" -gt "$LIMIT_MIN" ]; then
      d_add D_ERR "grace period ${EFF_GRACE} min is longer than the selected scenarios' time limit (${LIMIT_MIN} min): scheduled attacks would never start inside the event"
    elif [ "$EFF_GRACE" -eq "$LIMIT_MIN" ]; then
      d_add D_WARN "grace period equals the time limit (${LIMIT_MIN} min) -- no attacks will occur during the event"
    fi
  fi
  # People-only red, but a scenario only works with Caldera's footholds or timer
  if [ "${RED_MODE:-}" = manual ]; then
    for c in $RANGE_SCENARIOS; do
      for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" NEEDS); do
        case "$n" in ENABLE_BEACONS|ENABLE_ATTACKS) d_add D_ERR "$c needs $(opt_field "$n" 3 | tr 'A-Z' 'a-z'), which Red = People only turns off. Pick Mixed for red, or drop $c.";; esac
      done
    done
  fi
  [ "$(getv ENABLE_LOCKOUT)" = 1 ] && [ "$(getv HD_AUTO_RECOVERY)" = 0 ] && d_add D_NOTE "lockouts are on and access-recovery tickets wait for a person: keep someone on Gold watching the queue"
  # Security Onion: the manager address is needed once the grid is part of the event
  if [ "$(getv ENABLE_SO)" = 1 ]; then
    if [ -z "$(getv SO_MANAGER_IP)" ]; then
      d_add D_ERR "Security Onion is on but its manager IP address is empty (type it in, or set SO_MANAGER_IP in scripts/range.env)"
    elif [ "$(getv SO_CLIENTS)" = manual ]; then
      d_add D_NOTE "Security Onion at $(getv SO_MANAGER_IP): the clients are left for Blue to set up (see docs/security-onion.md)"
    elif [ "$(getv SO_MODE)" = agent ] && [ -z "$(getv SO_AGENT_URL)" ]; then
      d_add D_ERR "Security Onion agent mode needs the Elastic Agent installer address (SOC > Downloads), or switch to syslog"
    fi
  fi
  N_ADV="$(echo "$CADV_UNION" | tr ',' '\n' | grep -c '[^[:space:]]')"
  base="$(sed -n 's/^CALDERA_ATTACK_INTERVAL_MIN=//p' "$REPO/provision/range.env" | head -1)"
  ATTACK_IV="$(range_interval "$PRACTICE_MIN" "$EFF_GRACE" "$N_ADV" "$TEMPO_PCT" "${base:-20}")"
  return 0
}

# the hits that can fire in this build: "scenario|id|label" lines
hits_list() {
  local c pf
  for c in $RANGE_SCENARIOS; do
    pf="$REPO/setups/$RANGE_SETUP/scenarios/$c/plants.tsv"; [ -f "$pf" ] || continue
    grep -v '^#' "$pf" | awk -F'|' -v L="$(getv ENABLE_LOCKOUT)" -v D="$(getv ENABLE_DESTRUCTIVE)" -v off=" $PLANTS_OFF " -v sc="$c" '
      $2=="hit"{ need=$6; on=1;
        if(need ~ /ENABLE_LOCKOUT/ && L!=1) on=0;
        if(need ~ /ENABLE_DESTRUCTIVE/ && D!=1) on=0;
        if(index(off, " " sc ":" $1 " ")>0) on=0;
        if(on) printf "%s|%s|%s\n", sc, $1, $3 }'
  done
}

# the choices as a file that range-up.sh and the presets both read
write_selection() { # FILE [description]   (a preset also records its group, difficulty and cost for the menus)
  {
    echo "# written by scripts/range-select.sh $(date '+%F %T')"
    [ -n "${2:-}" ] && echo "PRESET_DESC=\"$2\""
    [ -n "${PRESET_META:-}" ] && printf '%s\n' "$PRESET_META"
    echo "RANGE_SETUP=$RANGE_SETUP"
    echo "RANGE_SCENARIO=$RANGE_SCENARIO"
    echo "RANGE_SCENARIOS=\"$RANGE_SCENARIOS\""
    echo "WEB_VULNS=$WEB_VULNS"; echo "GRACE_MIN=$GRACE_MIN"; echo "GRACE_TYPED=$GRACE_TYPED"; echo "PRACTICE_MIN=$PRACTICE_MIN"; echo "TEMPO_PCT=$TEMPO_PCT"
    echo "PLANTS_OFF=\"$PLANTS_OFF\""
    echo "CALDERA_ADVERSARIES=\"$CALDERA_ADVERSARIES\""
    for k in $(opt_keys); do echo "$k=$(getv "$k")"; done
    # empty values are left out so that scripts/range.env can still supply them
    for k in $(set_keys); do [ -n "$(getv "$k")" ] && echo "$k=\"$(getv "$k")\""; done
  } > "$1"
}
# "$1.50" from the one-line cost estimate
cost_amount() { cost_line | sed -n 's/^[^$]*\(\$[0-9][0-9.,]*\).*/\1/p' | head -1; }
# save the choices as one of your own presets: 0, or 1 with SAVE_ERR set
save_preset() { # NAME [description]
  local name="$1" desc="${2:-}" g
  preset_name_ok "$name" || { SAVE_ERR="a preset name is letters, digits, - and _ (up to 40)"; return 1; }
  [ -f "$REPO/presets/$name.env" ] && { SAVE_ERR="'$name' is one of the shipped presets; pick another name"; return 1; }
  diagnose
  [ -n "$D_ERR" ] && { SAVE_ERR="fix the errors first: $(printf '%s' "$D_ERR" | head -1)"; return 1; }
  mkdir -p "$PRESET_LOCAL"
  [ -n "$desc" ] || desc="$(echo "$RANGE_SCENARIOS" | sed 's/baseline/Baseline/g; s/tier-/Tier /g; s/ Tier/ + Tier/g; s/Baseline Tier/Baseline + Tier/g'), $(fmt_min "$PRACTICE_MIN")"
  desc="$(printf '%s' "$desc" | tr -d '"$`\\' | cut -c1-120)"
  ( CALDERA_ADVERSARIES="$CADV_UNION"; [ "$GRACE_TYPED" = 1 ] || GRACE_MIN="$EFF_GRACE"
    PRESET_META="PRESET_GROUP=yours
PRESET_LEVEL=${LEVEL_AVG:-}
PRESET_COST=$(cost_amount | tr -d '$,')"
    write_selection "$PRESET_LOCAL/$name.env" "$desc" ) || { SAVE_ERR="could not write presets/local/$name.env"; return 1; }
  return 0
}

# the menus (pick_tui, pick_gui, confirm_destructive)
. "$REPO/scripts/range-ui.sh"

# --preset-table: one line per preset (name|group|level|minutes|cost|yours|description), worked out the way a build would
#   --preset-table --write   also records PRESET_LEVEL and PRESET_COST in the shipped presets (a test keeps them honest)
preset_table() {
  local f n d g
  for f in "$REPO"/presets/*.env "$PRESET_LOCAL"/*.env; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .env)"
    (
      reset_defaults; . "$f"
      [ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"; RANGE_SCENARIOS="$(scen_ids "$RANGE_SCENARIOS")"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
      enforce; cascade_off; enforce; diagnose
      g="${PRESET_GROUP:-Other}"; [ "$(dirname "$f")" = "$PRESET_LOCAL" ] && g=yours
      printf '%s|%s|%s|%s|%s|%s|%s\n' "$n" "$g" "${LEVEL_AVG:-?}" "$PRACTICE_MIN" "$(cost_amount)" "$([ "$g" = yours ] && echo 1 || echo 0)" "$PRESET_DESC"
    )
  done
}
if [ "$PRESET_TABLE" = 1 ]; then
  preset_table | while IFS='|' read -r n g lv mn cost yours desc; do
    printf '%s|%s|%s|%s|%s|%s|%s\n' "$n" "$g" "$lv" "$mn" "$cost" "$yours" "$desc"
    if [ "$PRESET_WRITE" = 1 ] && [ "$yours" = 0 ]; then
      f="$REPO/presets/$n.env"; grep -v '^PRESET_LEVEL=\|^PRESET_COST=' "$f" > "$f.new"
      printf 'PRESET_LEVEL=%s\nPRESET_COST=%s\n' "$lv" "$(echo "$cost" | tr -d '$,')" >> "$f.new"; mv "$f.new" "$f"
    fi
  done
  exit 0
fi

enforce
if [ "$YES" = 0 ] && [ "$CHECK" = 0 ] && [ -z "$PRESET" ] && [ "$LAST" = 0 ] && [ -z "$SETUP_ARG$SCEN_ARG$SCENS_ARG" ] && [ ${#SETS[@]} -eq 0 ] && [ ${#VALS[@]} -eq 0 ] && [ ${#PLANTS_ARG[@]} -eq 0 ]; then
  if [ "$MODE" = gui ]; then pick_web; elif [ "$MODE" = dialogs ]; then pick_gui; else pick_tui; fi
fi
cascade_off; enforce
case "$GRACE_MIN" in ""|*[!0-9]*) echo "grace period must be a whole number of minutes" >&2; exit 2;; esac
for k in $(set_keys); do set_valid "$k" "$(getv "$k")" || { echo "$(bad_value "$k" "$(getv "$k")")" >&2; exit 2; }; done
# the selection file is sourced later by bash and zsh: allow plain names only
case "$RANGE_SETUP$RANGE_SCENARIOS" in *[!A-Za-z0-9_\ -]*) echo "setup and scenario names: letters, digits, - and _ only" >&2; exit 2;; esac
case "$PLANTS_OFF" in *[!A-Za-z0-9_:\ -]*) echo "plant ids: letters, digits, - _ and : only" >&2; exit 2;; esac
case "$WEB_VULNS" in *[!a-z0-9_,]*) echo "web plugin list: names separated by commas (for example sqli,xss)" >&2; exit 2;; esac
[ -f "$REPO/setups/$RANGE_SETUP/setup.env" ] || { echo "unknown setup: $RANGE_SETUP" >&2; exit 2; }
for c in $RANGE_SCENARIOS; do
  [ -f "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" ] || { echo "unknown scenario '$c' for $RANGE_SETUP" >&2; exit 2; }
done
# --check: report the resulting choices and the checks, save nothing (the browser menu calls this live)
if [ "$CHECK" = 1 ]; then
  diagnose
  p() { printf '%s\t%s\n' "$1" "$2"; }
  p SETUP "$RANGE_SETUP"; p SCENARIOS "$RANGE_SCENARIOS"; p PRACTICE_MIN "$PRACTICE_MIN"
  p COST "$(cost_line)"
  p GRACE_MIN "$GRACE_MIN"; p GRACE_TYPED "$GRACE_TYPED"; p EFF_GRACE "$EFF_GRACE"; p REC_GRACE "$REC_GRACE"
  p LIMIT_MIN "$LIMIT_MIN"; p TEMPO_PCT "$TEMPO_PCT"; p LEVEL_AVG "$LEVEL_AVG"; p ATTACK_IV "$ATTACK_IV"; p N_ADV "$N_ADV"; p CONDENSED "$CONDENSED"
  p CADV "$CADV_UNION"; p PLANTS_OFF "$PLANTS_OFF"; p WEB_VULNS "$WEB_VULNS"
  for k in $(opt_keys); do p OPT "$k=$(getv "$k")"; done
  for k in $(set_keys); do p SET "$k=$(getv "$k")"; done
  for c in $RANGE_SCENARIOS; do for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" NEEDS); do p FORCED "$n=$c"; done; done
  hits_list | while IFS= read -r line; do p HIT "$line"; done
  [ -n "$D_ERR" ]  && printf '%s\n' "$D_ERR"  | while IFS= read -r line; do p ERR "$line"; done
  [ -n "$D_WARN" ] && printf '%s\n' "$D_WARN" | while IFS= read -r line; do p WARN "$line"; done
  [ -n "$D_NOTE" ] && printf '%s\n' "$D_NOTE" | while IFS= read -r line; do p NOTE "$line"; done
  exit 0
fi
# timing and consistency checks (same code the menus show live)
diagnose
GRACE_MIN="$EFF_GRACE"
[ -n "$D_NOTE" ] && printf '%s\n' "$D_NOTE" | sed 's/^/note: /'
[ -n "$D_WARN" ] && printf '%s\n' "$D_WARN" | sed 's/^/warning: /'
[ -n "$D_ERR" ] && { printf '%s\n' "$D_ERR" >&2; exit 2; }
# always rebuilt from the selected scenarios: a saved selection must not keep a stale list
CALDERA_ADVERSARIES="$CADV_UNION"
if [ -n "$SAVE_PRESET" ]; then
  save_preset "$SAVE_PRESET" "$PRESET_DESC_ARG" || { echo "$SAVE_ERR" >&2; exit 2; }
  echo "saved preset $SAVE_PRESET"; exit 0
fi
# destructive builds: show the hits that can fire and make the organizer confirm BEFORE saving
if [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ]; then
  echo; echo "DESTRUCTIVE RED is ON. Hits that can fire this build (door open -> scored service down):"
  hits_list | awk -F'|' '{ printf "   %-10s %-20s %s\n", $1, $2, $3 }'
  if [ "$YES" = 0 ]; then
    confirm_destructive || { echo "aborted; nothing saved" >&2; exit 1; }
  fi
fi
write_selection "$SEL"
echo "Selection: setup=$RANGE_SETUP scenarios=\"$RANGE_SCENARIOS\""
printf "  %-24s %s\n" "Grace period" "${GRACE_MIN} min"
printf "  %-24s %s\n" "Practice length" "${PRACTICE_MIN} min"
printf "  %-24s %s\n" "Cost" "$(cost_line | sed 's/^Estimated cost: //')"
printf "  %-24s %s\n" "Red tempo" "${TEMPO_PCT}% of the base attack interval"
if [ -n "$(getv BLUE_TEAMS)" ]; then   # several Blue teams: each team's network and how hard it is (scripts/lib-teams.sh)
  ( BLUE_TEAMS="$(getv BLUE_TEAMS)" ENABLE_WINDOWS="$(getv ENABLE_WINDOWS)" CALDERA_ATTACK_INTERVAL_MIN="$(config_value CALDERA_ATTACK_INTERVAL_MIN)"; REPO_DIR="$REPO"; . "$REPO/scripts/lib-teams.sh"
    for k in $(team_ids); do
      printf "  %-24s %s\n" "Blue team $k" "$(team_people "$k") players, $(team_network "$k") network ($(team_boxes "$k") boxes), load $(team_pressure "$k") = $(team_level "$k"), attacks every $(team_cadence "$k") min"
    done )
fi
printf "  %-24s %s\n" "Web extras" "$([ -n "$WEB_VULNS" ] && echo custom || echo "scenario default")"
[ -n "$PLANTS_OFF" ] && printf "  %-24s %s\n" "Plants off" "$PLANTS_OFF"
for k in $(opt_keys); do printf "  %-24s %s\n" "$(opt_field "$k" 3)" "$([ "$(getv "$k")" = 1 ] && echo on || echo off)"; done
for k in $(set_keys); do printf "  %-24s %s\n" "$k" "$(getv "$k")"; done
