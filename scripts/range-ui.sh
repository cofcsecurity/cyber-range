# shellcheck shell=bash
# The selector's menus: pick_tui (terminal), pick_gui (macOS dialogs) and
# confirm_destructive. Sourced by range-select.sh, which supplies the helpers
# they call (opt_keys, opt_field, set_keys, set_field, set_valid, getv, meta,
# scenarios, setups, enforce, cascade_off, reset_defaults, diagnose, hits_list).
# Written for bash 3.2 (macOS /bin/bash): no associative arrays, mapfile or read -i.
#
# Terminal tricks used below: the alternate screen and cursor codes are standard
# xterm control sequences (https://invisible-island.net/xterm/ctlseqs/ctlseqs.html);
# colour is switched off when NO_COLOR is set (https://no-color.org/).
#
# Design notes (see docs/selector.md, "The menus"):
#   * the checks the build would run are shown LIVE, so nothing is refused after the menu closes
#   * Enter never builds; building asks once
#   * colour is never the only signal: every state also has a glyph or a word
#   * NO_COLOR and non-UTF-8 terminals get plain output

# ----------------------------------------------------------------- shared text
RED_BEHAVIOUR="ENABLE_DESTRUCTIVE ENABLE_LOCKOUT ENABLE_LATERAL ENABLE_REHITS"

scen_name() { # scenario -> the short teaser (SCENARIO_BLURB), else the first part of SCENARIO_DESC
  local f="$REPO/setups/$RANGE_SETUP/scenarios/$1/scenario.env" b
  b="$(meta "$f" SCENARIO_BLURB)"
  [ -n "$b" ] && { echo "$b"; return; }
  meta "$f" SCENARIO_DESC | sed -e 's/ *Organizer notes:.*//' -e 's/\.$//'
}
# --- who plays red and gold: RED_MODE / GOLD_MODE (auto, mixed, manual).
# apply_modes in range-select.sh turns them into switches; in Mixed the
# workload rows under each side say what the automation still does.
RED_WORK="ENABLE_BEACONS ENABLE_ATTACKS"
GOLD_WORK="HD_AUTO_RECOVERY HD_AUTO_APPLY HD_AUTO_REPLY"
GOLD_OPTS="ENABLE_RECOVERY ENABLE_WIN_LIFELINE"
TIME_KEYS="SCHEDULE_FIT DIFFICULTY CLOCK_START"   # value settings that belong under Timing
TEAM_KEYS="ENABLE_CALDERA $RED_WORK $GOLD_OPTS"
red_mode() { echo "${RED_MODE:-auto}"; }
gold_mode() { echo "${GOLD_MODE:-auto}"; }
mode_word() { case "$1" in auto) echo Automated;; mixed) echo Mixed;; manual) echo "People only";; esac; }
red_needs_auto() { # the selected scenarios that need Caldera's footholds or timer
  local c n out=""
  for c in $RANGE_SCENARIOS; do
    for n in $(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" NEEDS); do
      case "$n" in ENABLE_BEACONS|ENABLE_ATTACKS) case " $out " in *" $c "*) ;; *) out="${out:+$out }$c";; esac;; esac
    done
  done
  echo "$out"
}
set_red() { RED_MODE="$1"; apply_modes; cascade_off; enforce; }
set_gold() { GOLD_MODE="$1"; apply_modes; }
in_list() { case " $2 " in *" $1 "*) return 0;; esac; return 1; }
set_value_help() { # key value -> the one-line meaning of that value (from the registry's help column)
  set_field "$1" 5 | tr ';' '\n' | awk -F= -v v="$2" '$1==v {sub(/^[^=]*=/, ""); print; exit}'
}
preset_names() { # non-tier presets first, then tier-1..tier-10 in order
  ( cd "$REPO/presets" && ls *.env | sed 's/\.env$//' | grep -v '^tier-'; ls *.env | sed 's/\.env$//' | grep '^tier-' | sort -t- -k2 -n )
}
is_red() { case " $RED_BEHAVIOUR " in *" $1 "*) return 0;; esac; return 1; }
friendly_min() { # 60 -> "1 h", 435 -> "7 h 15 min"
  local m="$1"; [ "$m" -ge 60 ] 2>/dev/null || { echo "${m} min"; return; }
  if [ $((m % 60)) -eq 0 ]; then echo "$((m / 60)) h"; else echo "$((m / 60)) h $((m % 60)) min"; fi
}
parse_minutes() { # "60", "1h", "2h", "day", "90m" -> minutes (empty if not understood)
  case "$1" in
    day|full|fullday) echo 435;;
    *h) case "${1%h}" in ''|*[!0-9]*) ;; *) echo $(( ${1%h} * 60 ));; esac;;
    *m) case "${1%m}" in ''|*[!0-9]*) ;; *) echo "${1%m}";; esac;;
    ''|*[!0-9]*) ;;
    *) echo "$1";;
  esac
}
attack_line() { # one line about the Caldera schedule (needs diagnose first)
  if [ "$(getv ENABLE_ATTACKS)" = 1 ]; then
    echo "scheduled attacks start ${EFF_GRACE} min after handover, then about every ${ATTACK_IV} min (red tempo ${TEMPO_PCT}%)"
  else
    echo "scheduled attacks are off"
  fi
}
summary_text() { # plain multi-line summary of the current choices (GUI review)
  local k on="" red="" n
  diagnose
  echo "Scenarios: $RANGE_SCENARIOS"
  [ -n "$LIMIT_MIN" ] && echo "Designed length: up to ${LIMIT_MIN} min   Practice: $(friendly_min "$PRACTICE_MIN") (${PRACTICE_MIN} min)" || echo "Practice: $(friendly_min "$PRACTICE_MIN")"
  echo "Grace: ${EFF_GRACE} min   $(attack_line)"
  for k in $(opt_keys); do
    [ "$(getv "$k")" = 1 ] || continue
    if is_red "$k"; then red="${red:+$red, }$(opt_field "$k" 3)"; else on="${on:+$on, }$(opt_field "$k" 3)"; fi
  done
  echo "On: ${on:-nothing}"
  [ -n "$red" ] && echo "RED BEHAVIOUR: $red"
  if [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ]; then n="$(hits_list | grep -c .)"; echo "$n hits can fire and take services down."; fi
  [ -n "$PLANTS_OFF" ] && echo "Plants off: $PLANTS_OFF"
  [ -n "$D_ERR" ]  && { echo; printf '%s\n' "$D_ERR"  | sed 's/^/FIX: /'; }
  [ -n "$D_WARN" ] && { echo; printf '%s\n' "$D_WARN" | sed 's/^/Warning: /'; }
  [ -n "$D_NOTE" ] && { echo; printf '%s\n' "$D_NOTE" | sed 's/^/Note: /'; }
  return 0
}

# the typed confirmation for a destructive build (terminal prompt or dialog)
confirm_destructive() {
  local n txt out
  if [ "$MODE" = dialogs ]; then
    n="$(hits_list | grep -c .)"
    txt="$(hits_list | head -12 | awk -F'|' '{printf "- %s: %s\n", $1, $3}')"
    [ "$n" -gt 12 ] && txt="$txt
...and $((n - 12)) more"
    out="$(osa -e "display dialog \"$(as_q "DESTRUCTIVE RED is ON.
Red will take scored services down through doors Blue can close ($n hits can fire):

$txt

Type yes to build.")\" default answer \"\" with title \"Cyber Range\" with icon caution buttons {\"Cancel\", \"Build\"} default button \"Cancel\"" 2>/dev/null)" || return 1
    [ "$(printf '%s' "$out" | sed -n 's/.*text returned:\(.*\)$/\1/p')" = yes ]
  else
    read -r -p "Type 'yes' to build with destructive red: " out
    [ "$out" = yes ]
  fi
}

# =================================================================== TERMINAL
ui_colors() {
  if [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
    B=$'\033[1m'; D=$'\033[2m'; RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; CYN=$'\033[36m'; MAG=$'\033[35m'; INV=$'\033[7m'; Z=$'\033[0m'
  else B=""; D=""; RED=""; GRN=""; YEL=""; CYN=""; MAG=""; INV=""; Z=""; fi
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) G_OK="✔"; G_ERR="✖"; G_WARN="▲"; G_CUR="▸"; G_RULE="─"; G_DOT="·"; G_ARR="→";;
    *) G_OK="+"; G_ERR="x"; G_WARN="!"; G_CUR=">"; G_RULE="-"; G_DOT="-"; G_ARR="->";;
  esac
}
ui_size() {
  set -- $(stty size 2>/dev/null); ROWS="${1:-24}"; COLS="${2:-80}"; W=$COLS; [ "$W" -gt 100 ] && W=100; [ "$W" -lt 50 ] && W=50
  if [ "${RULE_W:-0}" != "$W" ]; then local i; RULE=""; for ((i=0; i<W-2; i++)); do RULE="$RULE$G_RULE"; done; RULE_W="$W"; fi
}
ui_cut() { printf '%s' "$1" | cut -c1-"$2"; }
ui_ln() { OUT="$OUT$1"$'\033[K\n'; NL_COUNT=$((NL_COUNT + 1)); }
ui_paint() { printf '\033[H%s\033[J' "$OUT"; }
ui_enter() {
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "the terminal menu needs an interactive terminal. Use --gui, or pass --preset / --scenarios / --set flags (see --help)." >&2; exit 2
  fi
  ui_colors; UI_ACTIVE=1
  printf '\033[?1049h\033[?25l'
  trap 'ui_leave; exit 130' INT TERM
  trap ui_leave EXIT
}
ui_leave() { [ "${UI_ACTIVE:-0}" = 1 ] || return 0; UI_ACTIVE=0; printf '\033[?25h\033[?1049l'; trap - EXIT INT TERM; }
ui_key() { # sets KEY: up down left right enter space esc quit, or the character
  local k rest=""
  IFS= read -rsn1 k || { KEY=quit; return; }
  case "$k" in
    $'\033') # the tail of an arrow sequence arrives within a millisecond; wait 0.1 s (bash 3.2 has no fractional read -t)
             local oldtty; oldtty="$(stty -g 2>/dev/null)"; stty -icanon min 0 time 1 2>/dev/null
             rest="$(dd bs=1 count=2 2>/dev/null)"; stty "$oldtty" 2>/dev/null
             case "$rest" in '[A') KEY=up;; '[B') KEY=down;; '[C') KEY=right;; '[D') KEY=left;; '') KEY=esc;; *) KEY=other;; esac;;
    '') KEY=enter;; ' ') KEY=space;; $'\004') KEY=quit;; *) KEY="$k";;
  esac
}
ui_ask() { # label default -> ASK (empty = unchanged); the prompt sits on the last line
  printf '\033[%d;1H\033[K\033[?25h' "$ROWS"
  read -r -e -p "$1 [$2]: " ASK || ASK=""
  printf '\033[?25l'
}
ui_yesno() { # question -> 0 for y
  printf '\033[%d;1H\033[K%s%s [y/N] %s' "$ROWS" "$B" "$1" "$Z"
  ui_key; [ "$KEY" = y ] || [ "$KEY" = Y ]
}

# --- generic checklist/chooser. Caller fills M_LAB[] M_TAG[] M_COL[] M_ON[].
#     mode multi: space toggles, enter accepts; single: enter picks the row (M_IDX).
ui_menu() { # title help mode -> 0 accepted, 1 cancelled
  local title="$1" help="$2" mode="$3" cur=0 top=0 n i vis box line tag tagw lw
  n=${#M_LAB[@]}; M_FLASH=""; cur="${M_START:-0}"; M_START=0; [ "$cur" -ge "$n" ] && cur=0
  while :; do
    ui_size; vis=$((ROWS - 7)); [ "$vis" -lt 4 ] && vis=4
    [ "$cur" -lt "$top" ] && top=$cur
    [ "$cur" -ge $((top + vis)) ] && top=$((cur - vis + 1))
    OUT=""; NL_COUNT=0
    ui_ln "${B}${title}${Z}"; ui_ln "${D}${help:0:$((W - 2))}${Z}"; ui_ln "${D}${RULE}${Z}"
    i=$top
    while [ "$i" -lt "$n" ] && [ "$i" -lt $((top + vis)) ]; do
      tag="${M_TAG[$i]}"; tagw=${#tag}; lw=$((W - 10 - tagw))
      printf -v line '%-*s' "$lw" "${M_LAB[$i]:0:$lw}"
      box=""; [ "$mode" = multi ] && { [ "${M_ON[$i]}" = 1 ] && box="[x] " || box="[ ] "; }
      if [ "$i" = "$cur" ]; then ui_ln " ${CYN}${G_CUR}${Z} ${INV}${box}${line} ${tag}${Z}"
      else ui_ln "   ${M_COL[$i]}${box}${line} ${D}${tag}${Z}"; fi
      i=$((i + 1))
    done
    [ "$n" -gt "$vis" ] && ui_ln "${D}   $((cur + 1)) of $n${Z}"
    ui_ln ""; [ -n "$M_FLASH" ] && ui_ln "${YEL}${M_FLASH}${Z}"
    if [ "$mode" = multi ]; then ui_ln "${D}up/down move ${G_DOT} space toggle ${G_DOT} a all ${G_DOT} n none ${G_DOT} enter done ${G_DOT} esc cancel${Z}"
    else ui_ln "${D}up/down move ${G_DOT} enter choose ${G_DOT} esc cancel${Z}"; fi
    ui_paint; M_FLASH=""
    ui_key
    case "$KEY" in
      up|k) [ "$cur" -gt 0 ] && cur=$((cur - 1));;
      down|j) [ "$cur" -lt $((n - 1)) ] && cur=$((cur + 1));;
      space) [ "$mode" = multi ] && { [ "${M_ON[$cur]}" = 1 ] && M_ON[$cur]=0 || M_ON[$cur]=1; };;
      a) [ "$mode" = multi ] && for ((i=0; i<n; i++)); do M_ON[$i]=1; done;;
      n) [ "$mode" = multi ] && for ((i=0; i<n; i++)); do M_ON[$i]=0; done;;
      enter) if [ "$mode" = single ]; then M_IDX=$cur; return 0; else
                     if [ -n "${M_NEED_ONE:-}" ] && ! printf '%s\n' "${M_ON[@]}" | grep -qx 1; then M_FLASH="$M_NEED_ONE"; else return 0; fi; fi;;
      esc|q|quit) return 1;;
    esac
  done
}

# --- the sub-menus
tui_pick_scenarios() {
  local c i=0 on
  M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); M_NEED_ONE="pick at least one scenario"
  SC_LIST=()
  for c in $(scenarios "$RANGE_SETUP"); do
    SC_LIST+=("$c")
    M_LAB+=("$(printf '%-9s %s' "$c" "$(scen_name "$c")")")
    d="$(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" DIFFICULTY)"; l="$(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" TIME_LIMIT_MIN)"
    M_TAG+=("level ${d:-?}/5 ${G_DOT} ${l:-?} min")
    case "$d" in 1|2) M_COL+=("$GRN");; 4|5) M_COL+=("$RED");; *) M_COL+=("");; esac
    case " $RANGE_SCENARIOS " in *" $c "*) M_ON+=(1);; *) M_ON+=(0);; esac
  done
  ui_menu "Scenarios" "Space to stack several; they all run on the same build. level = difficulty, then designed length." multi || { unset M_NEED_ONE; return 1; }
  unset M_NEED_ONE
  RANGE_SCENARIOS=""; for ((i=0; i<${#SC_LIST[@]}; i++)); do [ "${M_ON[$i]}" = 1 ] && RANGE_SCENARIOS="${RANGE_SCENARIOS:+$RANGE_SCENARIOS }${SC_LIST[$i]}"; done
  RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
  # drop per-plant switches for scenarios that are no longer selected
  local keep="" t; for t in $PLANTS_OFF; do case " $RANGE_SCENARIOS " in *" ${t%%:*} "*) keep="${keep:+$keep }$t";; esac; done; PLANTS_OFF="$keep"
  enforce; DIRTY=1; return 0
}
tui_pick_preset() {
  local p i=0
  M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); PR_LIST=()
  for p in $(preset_names); do
    PR_LIST+=("$p"); M_LAB+=("$(printf '%-16s %s' "$p" "$(meta "$REPO/presets/$p.env" PRESET_DESC)")"); M_TAG+=(""); M_COL+=(""); M_ON+=(0)
  done
  ui_menu "Start from a preset" "This replaces your current choices; you can still change everything afterwards." single || return 1
  p="${PR_LIST[$M_IDX]}"
  reset_defaults; . "$REPO/presets/$p.env"; LOADED_PRESET="$p"
  [ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
  enforce; DIRTY=1; FLASH="loaded preset $p"; return 0
}
tui_pick_plants() {
  local c pf id kind label need i=0 off keep="" t
  M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); PL_SC=(); PL_ID=()
  for c in $RANGE_SCENARIOS; do
    pf="$REPO/setups/$RANGE_SETUP/scenarios/$c/plants.tsv"; [ -f "$pf" ] || continue
    while IFS='|' read -r id kind label _ _ need; do
      case "$id" in ''|'#'*) continue;; esac
      PL_SC+=("$c"); PL_ID+=("$id")
      M_LAB+=("$(printf '%-9s %-22s %s' "$c" "$id" "$label")")
      if [ "$kind" = hit ]; then M_TAG+=("hit${need:+ needs ${need#ENABLE_}}"); M_COL+=("$RED"); else M_TAG+=("plant"); M_COL+=(""); fi
      case " $PLANTS_OFF " in *" $c:$id "*) M_ON+=(0);; *) M_ON+=(1);; esac
    done < "$pf"
  done
  [ "${#M_LAB[@]}" -gt 0 ] || { FLASH="the selected scenarios have no plants.tsv"; return 1; }
  ui_menu "Plants and hits" "Checked = installed. Uncheck to leave one out. Red rows are hits (they only fire when their switch is on)." multi || return 1
  for t in $PLANTS_OFF; do case " $RANGE_SCENARIOS " in *" ${t%%:*} "*) ;; *) keep="${keep:+$keep }$t";; esac; done
  for ((i=0; i<${#PL_ID[@]}; i++)); do [ "${M_ON[$i]}" = 0 ] && keep="${keep:+$keep }${PL_SC[$i]}:${PL_ID[$i]}"; done
  PLANTS_OFF="$keep"; DIRTY=1; return 0
}
tui_pick_web() {
  local f v i=0 sel
  M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); WV_LIST=()
  for f in "$REPO"/provision/web/vulns/*.py; do
    v="$(basename "$f" .py)"; WV_LIST+=("$v"); M_LAB+=("$v"); M_TAG+=(""); M_COL+=("")
    case ",$WEB_VULNS," in *",$v,"*) M_ON+=(1);; *) M_ON+=(0);; esac
  done
  ui_menu "Web extras" "Checked = exactly these web bugs. Check none to keep each scenario's own set." multi || return 1
  sel=""; for ((i=0; i<${#WV_LIST[@]}; i++)); do [ "${M_ON[$i]}" = 1 ] && sel="${sel:+$sel,}${WV_LIST[$i]}"; done
  WEB_VULNS="$sel"; DIRTY=1; return 0
}
tui_pick_setup() {
  local s; M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); SU_LIST=()
  for s in $(setups); do SU_LIST+=("$s"); M_LAB+=("$(printf '%-12s %s' "$s" "$(meta "$REPO/setups/$s/setup.env" SETUP_DESC)")"); M_TAG+=(""); M_COL+=(""); M_ON+=(0); done
  ui_menu "Setup" "The network and company the scenarios run in. Switching setup resets the scenario choice." single || return 1
  s="${SU_LIST[$M_IDX]}"; [ "$s" = "$RANGE_SETUP" ] && return 0
  RANGE_SETUP="$s"; RANGE_SCENARIOS="$(scenarios "$s" | head -1)"; RANGE_SCENARIO="$RANGE_SCENARIOS"; PLANTS_OFF=""; enforce; DIRTY=1
}
# Practice and grace: pick from the usual values (same as the browser buttons), or choose Custom to type one.
tui_pick_time() { # practice | grace
  local kind="$1" i=0 v ans cur_i=0 half gv
  M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); TM_VAL=()
  if [ "$kind" = practice ]; then
    for v in "60|1 hour" "120|2 hours" "435|Full day (7 h 15 min)"; do TM_VAL+=("${v%%|*}"); M_LAB+=("${v#*|}"); M_TAG+=(""); M_COL+=(""); M_ON+=(0)
      [ "${v%%|*}" = "$PRACTICE_MIN" ] && { cur_i=$i; M_TAG[$i]="current"; }; i=$((i + 1)); done
    TM_VAL+=(custom); M_LAB+=("Custom: type a number of minutes"); M_TAG+=(""); M_COL+=(""); M_ON+=(0)
    [ "$cur_i" = 0 ] && [ "$PRACTICE_MIN" != 60 ] && { cur_i=$i; M_TAG[$i]="current: $PRACTICE_MIN min"; }
    M_START=$cur_i
    ui_menu "Practice length" "How long the practice runs once players sit down." single || return 1
  else
    half=$(( PRACTICE_MIN / 2 )); gv="$GRACE_MIN"
    TM_VAL+=(s); M_LAB+=("Suggested (${REC_GRACE:-?} min)"); M_TAG+=("follows the scenarios"); M_COL+=(""); M_ON+=(0)
    [ "$GRACE_TYPED" = 0 ] && { cur_i=0; M_TAG[0]="current, follows the scenarios"; }
    i=1
    for v in 5 10 15 30; do
      [ "$v" -lt "$half" ] || continue
      TM_VAL+=("$v"); M_LAB+=("$v min"); M_TAG+=(""); M_COL+=(""); M_ON+=(0)
      [ "$GRACE_TYPED" = 1 ] && [ "$v" = "$gv" ] && { cur_i=$i; M_TAG[$i]="current"; }; i=$((i + 1)); done
    TM_VAL+=(custom); M_LAB+=("Custom: type a number of minutes"); M_TAG+=(""); M_COL+=(""); M_ON+=(0)
    [ "$GRACE_TYPED" = 1 ] && [ "$cur_i" = 0 ] && { cur_i=$i; M_TAG[$i]="current: $gv min"; }
    M_START=$cur_i
    ui_menu "Grace period" "Quiet time after handover before the first attack." single || return 1
  fi
  ans="${TM_VAL[$M_IDX]}"
  if [ "$ans" = custom ]; then
    ui_ask "Minutes (like 45, 90m or 1h)" "$([ "$kind" = practice ] && echo "$PRACTICE_MIN" || echo "$GRACE_MIN")"
    [ -z "$ASK" ] && return 0
    v="$(parse_minutes "$ASK")"; ans="$v"
    if [ -z "$v" ] || [ "$v" -lt 1 ]; then FLASH="not a number of minutes: $ASK"; return 0; fi
    if [ "$kind" = practice ] && [ "$v" -lt 10 ]; then FLASH="practice must be at least 10 minutes"; return 0; fi
    if [ "$kind" = practice ] && [ "$v" -gt 1440 ]; then FLASH="practice can be at most 1440 minutes (24 hours)"; return 0; fi
  fi
  if [ "$kind" = practice ]; then PRACTICE_MIN="$ans"
  elif [ "$ans" = s ]; then GRACE_TYPED=0
  else GRACE_MIN="$ans"; GRACE_TYPED=1; fi
  DIRTY=1; return 0
}
tui_help() {
  OUT=""; NL_COUNT=0
  ui_ln "${B}Help${Z}"; ui_ln "${D}${RULE}${Z}"
  ui_ln " up/down or j/k   move          space / enter   toggle, or open the menu for the row"
  ui_ln " left/right       cycle a setting's values"
  ui_ln " p  start from a preset          c  choose scenarios (stack several)"
  ui_ln " x  plants and hits on/off       w  web extras (the web bugs)"
  ui_ln " s  setup (the network the scenarios run in)"
  ui_ln " b  BUILD (asks once)            q  quit, nothing saved"
  ui_ln ""
  ui_ln " ${B}Reading the screen${Z}"
  ui_ln " ${G_OK} ready, ${G_WARN} warning (you can still build), ${G_ERR} error (fix before building)"
  ui_ln " Red rows are the red-team behaviour switches. All are off by default:"
  ui_ln " with them off a build only plants things and nothing goes down."
  ui_ln " Changes that switch other options on or off are reported in yellow."
  ui_ln ""; ui_ln "${D}any key to go back${Z}"
  ui_paint; ui_key
}

# --- main screen rows: who plays what (with each side's workloads), options,
#     then grace, practice and the value settings.
#     row types: red/gold (mode), topt (an option under a team), tset (a 0/1
#     setting under a team), opt, grace, practice, set
tui_rows() {
  local k; R_T=(); R_K=(); R_L=(); R_RED=()
  # the same order as the browser page: setup, preset, scenarios, timing, who plays what, what gets built, settings
  [ "$(setups | wc -l | tr -d ' ')" -gt 1 ] && { R_T+=(setup); R_K+=(""); R_L+=("Setup"); R_RED+=(0); }
  R_T+=(preset scen practice grace); R_K+=("" "" "" ""); R_L+=("Preset" "Scenarios" "Practice length" "Grace period"); R_RED+=(0 0 0 0)
  for k in $TIME_KEYS; do R_T+=(tim); R_K+=("$k"); R_L+=("$(set_field "$k" 3 | sed 's/ (.*//')"); R_RED+=(0); done
  R_T+=(red); R_K+=(""); R_L+=("Red team"); R_RED+=(0)
  case "$(red_mode)" in
    mixed) for k in $RED_WORK; do R_T+=(topt); R_K+=("$k"); R_L+=("$(opt_field "$k" 3)"); R_RED+=(0); done
           R_T+=(tset); R_K+=(RED_TIMED_HITS); R_L+=("$(set_field RED_TIMED_HITS 3)"); R_RED+=(0);;
    manual) R_T+=(topt); R_K+=(ENABLE_CALDERA); R_L+=("Give red a Caldera server"); R_RED+=(0);;
  esac
  R_T+=(gold); R_K+=(""); R_L+=("Gold team"); R_RED+=(0)
  for k in $GOLD_OPTS; do R_T+=(topt); R_K+=("$k"); R_L+=("$(opt_field "$k" 3)"); R_RED+=(0); done
  if [ "$(gold_mode)" = mixed ]; then
    for k in $GOLD_WORK; do
      [ "$k" = HD_AUTO_RECOVERY ] && [ "$(getv ENABLE_RECOVERY)" != 1 ] && continue   # no desk, nothing to fix
      R_T+=(tset); R_K+=("$k"); R_L+=("$(set_field "$k" 3)"); R_RED+=(0)
    done
  fi
  for k in $(opt_keys); do
    in_list "$k" "$TEAM_KEYS" && continue   # shown under Who plays what
    R_T+=(opt); R_K+=("$k"); R_L+=("$(opt_field "$k" 3)"); is_red "$k" && R_RED+=(1) || R_RED+=(0)
  done
  for k in $(set_keys); do
    in_list "$k" "RED_MODE GOLD_MODE RED_TIMED_HITS $GOLD_WORK $TIME_KEYS" && continue   # shown above
    case "$k" in SO_*) [ "$(getv ENABLE_SO)" = 1 ] || continue;; esac   # only once Security Onion is on
    case "$k" in SO_AGENT_URL) [ "$(getv SO_MODE)" = agent ] || continue;; SO_SYSLOG_PORT) [ "$(getv SO_MODE)" = syslog ] || continue;; esac
    case "$k" in SO_MODE|SO_AGENT_URL|SO_SYSLOG_PORT) [ "$(getv SO_CLIENTS)" = install ] || continue;; esac
    R_T+=(set); R_K+=("$k"); R_L+=("$(set_field "$k" 3 | sed 's/ (.*//')"); R_RED+=(0)
  done
  NROWS=${#R_T[@]}
}
# the Security Onion rows come and go with its switches, so rebuild the row list when they change
tui_rows_if_changed() {
  local sig="$(getv ENABLE_SO)$(getv SO_CLIENTS)$(getv SO_MODE)$(getv RED_MODE)$(getv GOLD_MODE)$(getv ENABLE_RECOVERY)"
  [ "$sig" = "${ROWS_SIG:-}" ] && return 0
  ROWS_SIG="$sig"; tui_rows; [ "$CUR" -ge "$NROWS" ] && CUR=$((NROWS - 1)); return 0
}
opt_snapshot() { local k s=""; for k in $(opt_keys); do s="$s $k=$(getv "$k")"; done; echo "$s"; }
flash_changes() { # toggled-key before-snapshot -> FLASH naming what else moved
  local k old new on="" off=""
  for k in $(opt_keys); do
    [ "$k" = "$1" ] && continue
    old="$(echo "$2" | tr ' ' '\n' | sed -n "s/^$k=//p")"; new="$(getv "$k")"
    [ "$old" = "$new" ] && continue
    if [ "$new" = 1 ]; then on="${on:+$on, }$(opt_field "$k" 3)"; else off="${off:+$off, }$(opt_field "$k" 3)"; fi
  done
  FLASH=""; [ -n "$on" ] && FLASH="also switched on: $on"; [ -n "$off" ] && FLASH="${FLASH:+$FLASH; }also switched off: $off"
}
tui_row_act() { # dir (1 forward / -1 back)
  local t="${R_T[$CUR]}" k="${R_K[$CUR]}" before spec cands c idx cnt v need
  case "$t" in setup|preset|scen|practice|grace) [ "$1" = -1 ] && return 0;; esac   # these open a menu: left does nothing
  case "$t" in
    red|gold)
      # cycle auto -> mixed -> manual; red skips People only when a scenario needs Caldera's automation
      cands="auto mixed manual"; v="$(red_mode)"; [ "$t" = gold ] && v="$(gold_mode)"
      need=""; [ "$t" = red ] && need="$(red_needs_auto)"
      [ -n "$need" ] && cands="auto mixed"
      cnt=$(echo $cands | wc -w | tr -d ' '); idx=0
      for ((c=1; c<=cnt; c++)); do [ "$(echo $cands | cut -d' ' -f$c)" = "$v" ] && idx=$((c - 1)); done
      idx=$(( (idx + $1 + cnt) % cnt )); v="$(echo $cands | cut -d' ' -f$((idx + 1)))"
      if [ "$t" = red ]; then set_red "$v"; else set_gold "$v"; fi
      FLASH="$( [ "$t" = red ] && echo Red || echo Gold ) team: $(mode_word "$v")"
      [ -n "$need" ] && [ "$t" = red ] && FLASH="$FLASH (People only is not offered: $need needs Caldera's footholds or timer)"
      DIRTY=1;;
    tset)
      [ "$1" = -1 ] && return 0
      if [ "$(getv "$k")" = 0 ]; then eval "$k=1"; else eval "$k=0"; fi; DIRTY=1;;
    opt|topt)
      [ "$1" = -1 ] && return 0
      before="$(opt_snapshot)"
      if [ "$(getv "$k")" = 1 ]; then eval "$k=0"; cascade_off; enforce; else eval "$k=1"; enforce; fi
      flash_changes "$k" "$before"
      [ "$(echo "$before" | tr ' ' '\n' | sed -n "s/^$k=//p")" = "$(getv "$k")" ] && FLASH="$(opt_field "$k" 3) is required by the selected scenarios"
      DIRTY=1;;
    setup) tui_pick_setup && tui_rows;;
    preset) tui_pick_preset;;
    scen) tui_pick_scenarios;;
    grace) tui_pick_time grace;;
    practice) tui_pick_time practice;;
    set|tim)
      spec="$(set_field "$k" 4)"; cands=""
      case "$spec" in
        file) cands="$(ls "$REPO/setups/$RANGE_SETUP/runsheets/" 2>/dev/null | sed -n 's/\.tsv$//p' | tr '\n' '|')"; cands="|${cands%|}";;
        int|int:*|ip|url|"") ;;
        *) cands="$(echo "$spec" | tr ',' '|')";;
      esac
      if [ -n "$cands" ]; then
        # cycle through the allowed values
        cnt="$(echo "$cands" | awk -F'|' '{print NF}')"; idx=0
        for ((c=1; c<=cnt; c++)); do [ "$(echo "$cands" | cut -d'|' -f$c)" = "$(getv "$k")" ] && idx=$((c - 1)); done
        idx=$(( (idx + $1 + cnt) % cnt )); v="$(echo "$cands" | cut -d'|' -f$((idx + 1)))"
        eval "$k=\"\$v\""; DIRTY=1
      else
        ui_ask "$(set_field "$k" 3) ($(spec_words "$spec"))" "$(getv "$k")"
        if [ -n "$ASK" ]; then if set_valid "$k" "$ASK"; then eval "$k=\"\$ASK\""; DIRTY=1; else FLASH="not accepted: expected $(spec_words "$spec")"; fi; fi
      fi;;
  esac
}
tui_hint() { # sets HINT for the current row
  local t="${R_T[$CUR]}" k="${R_K[$CUR]}" p need="" d
  case "$t" in
    red) case "$(red_mode)" in
      auto) HINT="Automated: Caldera plants footholds at build, then attacks on a timer. Space or left/right to change.";;
      mixed) HINT="Mixed: your red team plays. The rows below are what still happens without them.";;
      manual) HINT="People only: no footholds, no timers; red fires hits with event-start.sh --fire. Below: keep a Caldera server, or not.";; esac;;
    gold) case "$(gold_mode)" in
      auto) HINT="Automated: the help desk answers every ticket. Space or left/right to change.";;
      mixed) HINT="Mixed: someone on Gold works the queue. The rows below are what the desk still does.";;
      manual) HINT="People only: every ticket waits for a person on Gold.";; esac;;
    tset) d="$(set_value_help "$k" "$(getv "$k")")"; HINT="${d:-$(set_field "$k" 3)}";;
    topt|opt) _field OPT_K OPT_ROW "$k" 4; d="$REPLY"
         for p in $(opt_field "$k" 5); do eval "[ \"\${$p:-0}\" = 1 ]" || { _field OPT_K OPT_ROW "$p" 3; need="${need:+$need, }$REPLY"; }; done
         HINT="$d${need:+  Needs: $need (switched on for you).}";;
    setup) HINT="The network and company the scenarios run in. Enter to choose.";;
    preset) HINT="A ready-made set of choices (scenarios, timing, who plays what). Enter to pick one; it replaces what you have chosen so far, and you can still change everything after.";;
    scen) HINT="What is planted on the network and what red does to it. Enter to choose; you can stack several and they all run together. level = difficulty out of 5.";;
    grace) HINT="Quiet minutes after handover before the first attack. Suggested follows the scenarios and shrinks with a short practice: ${REC_GRACE:-?} min here.";;
    practice) if [ "${CONDENSED:-0}" = 1 ]; then HINT="Shorter than the scenarios (${LIMIT_MIN} min): condensed, every event still happens, closer together."
              else HINT="How long the practice runs. 60 / 120 / 435 (full day), or any number of minutes."; fi;;
    set|tim) _field SET_K SET_ROW "$k" 3; HINT="$REPLY  [$(spec_words "$(set_field "$k" 4)")]"
         d="$(set_value_help "$k" "$(getv "$k")")"; [ -n "$d" ] && HINT="$(getv "$k"): $d";;
  esac
}
tui_checks() { # up to 5 lines of live feedback
  local shown=0 line n
  if [ -n "$D_ERR" ]; then while IFS= read -r line; do [ "$shown" -lt 5 ] && ui_ln " ${RED}${B}${G_ERR} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<EOF
$D_ERR
EOF
  fi
  if [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ] && [ "$shown" -lt 5 ]; then
    n="${HITS_N:-0}"; ui_ln " ${RED}${G_WARN} Destructive red is ON: $n hits can take services down (you type yes to confirm)${Z}"; shown=$((shown + 1)); fi
  if [ -n "$D_WARN" ]; then while IFS= read -r line; do [ "$shown" -lt 5 ] && ui_ln " ${YEL}${G_WARN} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<EOF
$D_WARN
EOF
  fi
  if [ -z "$D_ERR" ] && [ "$shown" -lt 5 ]; then ui_ln " ${GRN}${G_OK} Ready to build${Z}"; shown=$((shown + 1)); fi
  if [ -n "$D_NOTE" ] && [ "$shown" -lt 5 ]; then while IFS= read -r line; do [ "$shown" -lt 5 ] && ui_ln " ${D}${G_DOT} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<EOF
$D_NOTE
EOF
  fi
}
tui_draw() {
  local i k v c vis w lab val box cur line last_t="" sc_names fixed tmpl att h
  ui_size; w=$((W - 2)); OUT=""; NL_COUNT=0
  if [ "${DIRTY:-1}" = 1 ]; then
    diagnose; HITS_N="$(hits_list | grep -c .)"; DIRTY=0
    sc_names="${RANGE_SCENARIOS// /, }"; SC_LINE="$sc_names"
    [ "$(getv ENABLE_ATTACKS)" = 1 ] && att="attacks about every ${ATTACK_IV} min" || att="attacks off"
    TIMING_LINE="grace ${EFF_GRACE} min ${G_DOT} practice $(friendly_min "$PRACTICE_MIN")$([ "${CONDENSED:-0}" = 1 ] && echo " (condensed)") ${G_DOT} ${att}"
  fi
  local pad=$(( W - 36 - ${#RANGE_SETUP} )); [ "$pad" -lt 1 ] && pad=1
  printf -v tmpl '%*s' "$pad" ''
  ui_ln "${B}${CYN} CYBER RANGE${Z}${D}  build selector${tmpl}setup: ${RANGE_SETUP}${Z}"
  ui_ln "${D}${RULE}${Z}"
  fixed=$((3 + 8 + 1 + 1 + 5 + 1 + 3 + 1 + 1)); vis=$((ROWS - fixed)); [ "$vis" -lt 5 ] && vis=5
  [ "$CUR" -lt "$TOP" ] && TOP=$CUR
  [ "$CUR" -ge $((TOP + vis)) ] && TOP=$((CUR - vis + 1))
  i=$TOP
  while [ "$i" -lt "$NROWS" ] && [ "$i" -lt $((TOP + vis)) ]; do
    case "${R_T[$i]}" in
      setup|preset|scen) [ "$last_t" != pick ] && ui_ln " ${B}What to run${Z}"; last_t=pick;;
      practice|grace|tim) [ "$last_t" != time ] && { ui_ln ""; ui_ln " ${B}Timing${Z}"; }; last_t=time;;
      red|gold|topt|tset) [ "$last_t" != team ] && { ui_ln ""; ui_ln " ${B}Who plays what${Z}"; }; last_t=team;;
      opt) [ "$last_t" != opt ] && { ui_ln ""; ui_ln " ${B}What gets built${Z}"; }; last_t=opt;;
      *) [ "$last_t" != set ] && { ui_ln ""; ui_ln " ${B}Other settings${Z}"; }; last_t=set;;
    esac
    cur="  "; [ "$i" = "$CUR" ] && cur="${CYN}${G_CUR}${Z} "
    k="${R_K[$i]}"; lab="${R_L[$i]}"
    case "${R_T[$i]}" in
      red|gold) printf -v line '%-14s' "$lab"
        v="$(red_mode)"; [ "${R_T[$i]}" = gold ] && v="$(gold_mode)"
        val=""; for c in auto mixed manual; do
          if [ "$c" = "$v" ]; then val="$val${GRN}${B}(*) $(mode_word "$c")${Z}  "; else val="$val${D}( ) $(mode_word "$c")${Z}  "; fi
        done
        ui_ln " ${cur}${B}${line}${Z} ${val}";;
      topt|tset)
        if [ "${R_T[$i]}" = topt ]; then eval "v=\${$k:-0}"; else v="$(getv "$k")"; [ "$v" = 0 ] || v=1; fi
        [ "$v" = 1 ] && box="[x]" || box="[ ]"
        printf -v line '%-*s' $((w - 16)) "${lab:0:$((w - 16))}"
        if [ "$v" = 1 ]; then ui_ln " ${cur}    ${GRN}${box}${Z} ${line}"; else ui_ln " ${cur}    ${D}${box} ${line}${Z}"; fi;;
      opt)
        eval "v=\${$k:-0}"; [ "$v" = 1 ] && box="[x]" || box="[ ]"
        printf -v line '%-*s' $((w - 12)) "${lab:0:$((w - 12))}"
        if [ "${R_RED[$i]}" = 1 ] && [ "$v" = 1 ]; then ui_ln " ${cur}${RED}${B}${box} ${line}${Z}"
        elif [ "${R_RED[$i]}" = 1 ]; then ui_ln " ${cur}${RED}${box}${Z} ${line}"
        elif [ "$v" = 1 ]; then ui_ln " ${cur}${GRN}${box}${Z} ${B}${line}${Z}"
        else ui_ln " ${cur}${D}${box} ${line}${Z}"; fi;;
      setup) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${RANGE_SETUP}${Z} ${D}${G_ARR} enter to change${Z}";;
      preset) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${LOADED_PRESET:-none loaded}${Z} ${D}${G_ARR} enter to start from one${Z}";;
      scen) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${SC_LINE:0:$((w - 32))}${Z}"
        ui_ln "    ${D}$(printf '%-26s' '') level ${LEVEL_AVG:-?}/5 ${G_DOT} designed for ${LIMIT_MIN:-?} min ${G_DOT} red tempo ${TEMPO_PCT}%${Z}";;
      grace) if [ "$GRACE_TYPED" = 1 ]; then val="${GRACE_MIN} min"; else val="${EFF_GRACE} min ${D}(suggested)${Z}${B}"; fi
        [ "$(getv ENABLE_ATTACKS)" = 1 ] || val="${D}not used: scheduled attacks are off${Z}${B}"
        printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${val}${Z}";;
      practice) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}$(friendly_min "$PRACTICE_MIN")${Z}${D}$([ "${CONDENSED:-0}" = 1 ] && echo " (condensed to fit)")  ${G_ARR} enter to change${Z}";;
      set|tim) eval "val=\${$k:-}"; [ -z "$val" ] && val="(none)"
        printf -v line '%-42s' "${lab:0:42}"; ui_ln " ${cur}${line} ${B}${val:0:16}${Z}";;
    esac
    i=$((i + 1))
  done
  [ "$NROWS" -gt "$vis" ] && ui_ln "${D}   rows $((TOP + 1))-$((i)) of $NROWS ${G_DOT} scroll with up/down${Z}"
  ui_ln ""
  tui_checks
  ui_ln " ${D}Your range: ${TIMING_LINE}${Z}"
  tui_hint
  # the explanation can be long: wrap it over up to three lines instead of cutting it off
  while IFS= read -r h; do ui_ln "${CYN} ${h}${Z}"; done <<EOF
$(printf '%s' "$HINT" | fold -s -w $((w - 2)) | head -3)
EOF
  [ -n "$FLASH" ] && { ui_ln "${YEL} ${G_ARR} ${FLASH}${Z}"; }
  ui_ln "${D} up/down move ${G_DOT} enter/space change ${G_DOT} p preset ${G_DOT} c scenarios ${G_DOT} ? help ${G_DOT} ${Z}${B}b BUILD${Z}${D} ${G_DOT} q quit${Z}"
  ui_paint
}
pick_tui() {
  ui_enter
  # the setup comes first: the scenarios, plants and presets all belong to one
  if [ "$(setups | wc -l | tr -d ' ')" -gt 1 ]; then tui_pick_setup || { ui_leave; echo "cancelled; nothing saved" >&2; exit 1; }; fi
  CUR=0; TOP=0; DIRTY=1; FLASH=""; ROWS_SIG=""; tui_rows_if_changed
  while :; do
    tui_draw; FLASH=""
    ui_key
    case "$KEY" in
      up|k) [ "$CUR" -gt 0 ] && CUR=$((CUR - 1));;
      down|j) [ "$CUR" -lt $((NROWS - 1)) ] && CUR=$((CUR + 1));;
      space|enter) tui_row_act 1; tui_rows_if_changed;;
      right) tui_row_act 1; tui_rows_if_changed;;
      left) tui_row_act -1; tui_rows_if_changed;;
      p) tui_pick_preset; tui_rows_if_changed;;
      c) tui_pick_scenarios;;
      x) tui_pick_plants;;
      w) tui_pick_web;;
      s) tui_pick_setup && tui_rows;;
      '?'|h) tui_help;;
      b|B) diagnose
           if [ -n "$D_ERR" ]; then FLASH="fix the errors above before building"
           elif ui_yesno "Build the range with these choices?"; then ui_leave; cascade_off; enforce; return 0; fi;;
      q|Q|quit) if ui_yesno "Quit without building?"; then ui_leave; echo "cancelled; nothing saved" >&2; exit 1; fi;;
    esac
  done
}

# =================================================================== macOS DIALOGS
osa() { if [ -n "${RANGE_OSA_STUB:-}" ]; then "$RANGE_OSA_STUB" "$@"; else osascript "$@"; fi; }
as_q() { # escape for an AppleScript string literal; real newlines become \n
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR>1{printf "\\n"} {printf "%s",$0}'
}
as_list() { local out="" it; for it in "$@"; do out="$out\"$(as_q "$it")\","; done; printf '{%s}' "${out%,}"; }
# gui_choose PROMPT MULTI OK CANCEL: items in G_ITEMS[], defaults (0-based) in G_DEF[].
# Items must start with "NN · " (1-based). Sets G_PICK (0-based indexes, one per line). 1 = cancelled.
gui_choose() {
  local script defs="" i out
  for i in ${G_DEF[@]+"${G_DEF[@]}"}; do defs="$defs\"$(as_q "${G_ITEMS[$i]}")\","; done
  script="choose from list $(as_list "${G_ITEMS[@]}") with title \"Cyber Range\" with prompt \"$(as_q "$1")\" OK button name \"$3\" cancel button name \"$4\""
  [ -n "$defs" ] && script="$script default items {${defs%,}}"
  [ "$2" = 1 ] && script="$script with multiple selections allowed and empty selection allowed"
  out="$(osa -e "$script" 2>/dev/null)" || return 1
  [ "$out" = false ] && return 1
  G_PICK="$(printf '%s\n' "$out" | grep -oE '(^|, )[0-9]{2} · ' | grep -oE '[0-9]{2}' | while read -r n; do echo $((10#$n - 1)); done)"
  return 0
}
gui_num() { printf '%02d · ' "$(( $1 + 1 ))"; }
# gui_dialog TEXT BUTTONS(comma-separated) DEFAULT [icon] -> GUI_BTN ; exit status 1 = cancelled (esc)
gui_dialog() {
  local btns="" b out icon=""
  local IFS_OLD=$IFS; IFS=','; for b in $2; do btns="$btns\"$(as_q "$b")\","; done; IFS=$IFS_OLD
  [ -n "${4:-}" ] && icon=" with icon $4"
  out="$(osa -e "display dialog \"$(as_q "$1")\" with title \"Cyber Range\" buttons {${btns%,}} default button \"$(as_q "$3")\"$icon" 2>/dev/null)" || return 1
  GUI_BTN="$(printf '%s' "$out" | sed -n 's/^button returned:\([^,]*\).*/\1/p')"
  return 0
}
gui_text() { # TEXT DEFAULT -> GUI_TXT ; 1 = cancelled
  local out
  out="$(osa -e "display dialog \"$(as_q "$1")\" default answer \"$(as_q "$2")\" with title \"Cyber Range\" buttons {\"Cancel\", \"OK\"} default button \"OK\"" 2>/dev/null)" || return 1
  GUI_TXT="$(printf '%s' "$out" | sed -n 's/.*text returned:\(.*\)$/\1/p')"
}
gui_pick_minutes() { # PROMPT CURRENT SUGGESTED(or "") PRESETS("60|1 hour" ...) -> GUI_MIN (number, or "suggested") ; 1 = back
  local prompt="$1" cur="$2" sug="$3" p v i; shift 3
  G_ITEMS=(); G_DEF=(); GM_VAL=()
  if [ -n "$sug" ]; then G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})Suggested for this selection ($sug min)"); GM_VAL+=(suggested); fi
  for p in "$@"; do v="${p%%|*}"; G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})${p#*|}"); GM_VAL+=("$v"); done
  G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})Custom..."); GM_VAL+=(custom)
  for i in "${!GM_VAL[@]}"; do [ "${GM_VAL[$i]}" = "$cur" ] && G_DEF=("$i"); done
  [ ${#G_DEF[@]} -eq 0 ] && G_DEF=("$((${#GM_VAL[@]} - 1))")
  gui_choose "$prompt" 0 "Next" "Back" || return 1
  GUI_MIN="${GM_VAL[$G_PICK]}"
  if [ "$GUI_MIN" = custom ]; then
    while :; do
      gui_text "Minutes (you can type 90, 1h, 2h or day):" "${cur//[!0-9]/}" || return 1
      v="$(parse_minutes "$GUI_TXT")"; [ -n "$v" ] && [ "$v" -gt 0 ] && { GUI_MIN="$v"; break; }
      gui_dialog "\"$GUI_TXT\" is not a number of minutes." "OK" "OK" caution || return 1
    done
  fi
  return 0
}
gui_edit_settings() {
  local k i v spec idx n
  while :; do
    G_ITEMS=(); G_DEF=(); SK=()
    for k in $(set_keys); do SK+=("$k"); v="$(getv "$k")"; G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})$(set_field "$k" 3): ${v:-(none)}"); done
    gui_choose "Advanced settings. Pick one to change it." 0 "Change" "Done" || return 0
    k="${SK[$G_PICK]}"; spec="$(set_field "$k" 4)"
    case "$spec" in
      int|int:*|"")
        while :; do gui_text "$(set_field "$k" 3) (allowed: ${spec:-anything})" "$(getv "$k")" || break
          if set_valid "$k" "$GUI_TXT"; then eval "$k=\"\$GUI_TXT\""; break; fi
          gui_dialog "\"$GUI_TXT\" is not allowed for $k (allowed: $spec)." "OK" "OK" caution || break; done;;
      *)
        G_ITEMS=(); G_DEF=(); VALS_L=()
        if [ "$spec" = file ]; then VALS_L=("" $(ls "$REPO/setups/$RANGE_SETUP/runsheets/" 2>/dev/null | sed -n 's/\.tsv$//p'))
        else oldIFS=$IFS; IFS=','; VALS_L=($spec); IFS=$oldIFS; fi
        for i in "${!VALS_L[@]}"; do G_ITEMS+=("$(gui_num "$i")${VALS_L[$i]:-(none)}"); [ "${VALS_L[$i]}" = "$(getv "$k")" ] && G_DEF=("$i"); done
        gui_choose "$(set_field "$k" 3)" 0 "Set" "Cancel" && { v="${VALS_L[$G_PICK]}"; eval "$k=\"\$v\""; };;
    esac
  done
}
pick_gui() {
  [ "$(uname -s)" = Darwin ] && command -v osascript >/dev/null 2>&1 || { echo "--dialogs only works on macOS. Use --gui (browser) or --tui." >&2; exit 2; }
  local st=START from=custom k i c l d name p out act cur
  # ---- helper lists
  while :; do
    case "$st" in
    START)
      G_ITEMS=(); G_DEF=(); START_KIND=(); START_ARG=()
      if [ -f "$SEL" ]; then G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})Same as last build ($(. "$SEL"; echo "$RANGE_SCENARIOS"))"); START_KIND+=(last); START_ARG+=(""); fi
      for p in $(preset_names); do
        G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})$p - $(meta "$REPO/presets/$p.env" PRESET_DESC)"); START_KIND+=(preset); START_ARG+=("$p")
      done
      G_ITEMS+=("$(gui_num ${#G_ITEMS[@]})Custom - pick scenarios and options yourself"); START_KIND+=(custom); START_ARG+=("")
      G_DEF=(0)
      gui_choose "How do you want to start?

Pick a preset to begin from a ready-made build (you can change anything on the next screens), or Custom to choose everything yourself." 0 "Next" "Quit" || exit 1
      case "${START_KIND[$G_PICK]}" in
        last) . "$SEL"; from=preset; st=REVIEW;;
        preset) p="${START_ARG[$G_PICK]}"; reset_defaults; . "$REPO/presets/$p.env"
                [ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
                enforce; from=preset; st=REVIEW;;
        custom) from=custom; st=SCEN;;
      esac;;
    SCEN)
      G_ITEMS=(); G_DEF=(); SC_LIST=(); i=0
      for c in $(scenarios "$RANGE_SETUP"); do
        SC_LIST+=("$c"); d="$(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" DIFFICULTY)"; l="$(meta "$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env" TIME_LIMIT_MIN)"
        G_ITEMS+=("$(gui_num $i)$c - $(scen_name "$c") (level ${d:-?}/5, ${l:-?} min)")
        case " $RANGE_SCENARIOS " in *" $c "*) G_DEF+=("$i");; esac; i=$((i + 1))
      done
      [ ${#G_DEF[@]} -eq 0 ] && G_DEF=(0)
      if gui_choose "Which scenarios?

Hold Command to pick several; they all run on the same build. Level is how hard the scenario is (1 easy, 5 hard), then its designed length." 1 "Next" "Back"; then
        if [ -z "$G_PICK" ]; then gui_dialog "Pick at least one scenario." "OK" "OK" caution || exit 1; continue; fi
        RANGE_SCENARIOS=""; for i in $G_PICK; do RANGE_SCENARIOS="${RANGE_SCENARIOS:+$RANGE_SCENARIOS }${SC_LIST[$i]}"; done
        RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"; enforce; st=OPTS
      else st=START; fi;;
    OPTS)
      G_ITEMS=(); G_DEF=(); OK_KEYS=(); i=0
      for k in $(opt_keys); do
        OK_KEYS+=("$k"); name="$(opt_field "$k" 3)"; is_red "$k" && name="! $name"
        G_ITEMS+=("$(gui_num $i)$name - $(opt_field "$k" 4)"); [ "$(getv "$k")" = 1 ] && G_DEF+=("$i"); i=$((i + 1))
      done
      if gui_choose "Options for this build.

Everything marked ! is red-team behaviour: with all of those off, the build only plants things and nothing goes down. Options that need another option switch it on for you." 1 "Next" "Back"; then
        for k in $(opt_keys); do eval "$k=0"; done
        for i in $G_PICK; do eval "${OK_KEYS[$i]}=1"; done
        cascade_off; enforce; st=PRACT
      else st=SCEN; fi;;
    PRACT)
      if gui_pick_minutes "How long is the practice?

Hits and injects scheduled after this are dropped." "$PRACTICE_MIN" "" "60|1 hour (60 min)" "120|2 hours (120 min)" "435|Full day (435 min)"; then PRACTICE_MIN="$GUI_MIN"
        if [ "$(getv ENABLE_ATTACKS)" = 1 ]; then st=GRACE; else st=REVIEW; fi
      else st=OPTS; fi;;
    GRACE)
      diagnose
      [ "$GRACE_TYPED" = 0 ] && cur="suggested" || cur="$GRACE_MIN"
      if gui_pick_minutes "Grace period: how long after handover before scheduled attacks begin?

Players get this long to settle in first." "$cur" "${REC_GRACE:-$GRACE_MIN}" "5|5 minutes" "10|10 minutes" "15|15 minutes" "30|30 minutes"; then
        if [ "$GUI_MIN" = suggested ]; then GRACE_TYPED=0; GRACE_MIN="${REC_GRACE:-$GRACE_MIN}"; else GRACE_MIN="$GUI_MIN"; GRACE_TYPED=1; fi
        st=REVIEW
      else st=PRACT; fi;;
    REVIEW)
      cascade_off; enforce; diagnose
      out="$(summary_text)"
      if [ -n "$D_ERR" ]; then
        gui_dialog "$out" "Back,Edit..." "Edit..." stop || exit 1; act="$GUI_BTN"; [ "$act" = "Back" ] && act="Back"
      elif [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ]; then
        gui_dialog "$out" "Back,Edit...,Build" "Build" caution || exit 1; act="$GUI_BTN"
      else
        gui_dialog "$out" "Back,Edit...,Build" "Build" note || exit 1; act="$GUI_BTN"
      fi
      case "$act" in
        Build) return 0;;
        Back) if [ "$from" = preset ]; then st=START; elif [ "$(getv ENABLE_ATTACKS)" = 1 ]; then st=GRACE; else st=PRACT; fi;;
        *) st=EDIT;;
      esac;;
    EDIT)
      G_ITEMS=("01 · Scenarios" "02 · Options" "03 · Practice length and grace period" "04 · Advanced settings (recovery, re-hit interval, spread, runsheet, difficulty)" "05 · Back to the review")
      G_DEF=(4)
      gui_choose "What do you want to change?" 0 "Open" "Back" || { st=REVIEW; continue; }
      case "$G_PICK" in 0) st=SCEN;; 1) st=OPTS;; 2) st=PRACT;; 3) gui_edit_settings; st=REVIEW;; *) st=REVIEW;; esac
      from=preset;;
    esac
  done
}

# ===================================================================== BROWSER
# One page on a throwaway local server (scripts/range-web.py). It calls this
# script with --check for every change, so the checks are exactly the ones a
# build runs. On Build it prints the final choices as shell assignments.
pick_web() {
  local py="" c
  for c in python3 python; do
    if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys; sys.exit(sys.version_info<(3,6))' 2>/dev/null; then py="$c"; break; fi
  done
  [ -n "$py" ] || { echo "the browser menu needs Python 3.6+ (python3). Install it, or use --tui." >&2; exit 2; }
  local block
  block="$("$py" "$REPO/scripts/range-web.py" --repo "$REPO" ${RANGE_WEB_PORT:+--port "$RANGE_WEB_PORT"} ${RANGE_WEB_NOOPEN:+--no-open})" \
    || { echo "cancelled; nothing saved" >&2; exit 1; }
  eval "$block"
  YES=1   # the page already asked for the typed confirmation if it was needed
}
