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
preset_names() { # every preset name; the menu orders them by group
  ( cd "$PRESET_LOCAL" 2>/dev/null && ls *.env 2>/dev/null | sed 's/\.env$//'
    cd "$REPO/presets" && ls *.env | sed 's/\.env$//' | grep -v '^tier-'; ls *.env | sed 's/\.env$//' | grep '^tier-' | sort -t- -k2 -n )
}
# one preset file -> group|level|cost|minutes|description (read with awk, not sourced: fast enough for a menu)
preset_meta() {
  awk '
    /^PRESET_GROUP=/ { sub(/^[^=]*=/,""); gsub(/"/,""); g=$0 }
    /^PRESET_LEVEL=/ { sub(/^[^=]*=/,""); l=$0 }
    /^PRESET_COST=/  { sub(/^[^=]*=/,""); c=$0 }
    /^PRESET_DESC=/  { sub(/^[^=]*=/,""); gsub(/^"|"$/,""); d=$0 }
    { while (match($0, /PRACTICE_MIN=[0-9]+/)) { m=substr($0, RSTART+13, RLENGTH-13); $0=substr($0, RSTART+RLENGTH) } }
    END { printf "%s|%s|%s|%s|%s\n", (g==""?"Other":g), l, c, (m==""?120:m), d }' "$1"
}
group_rank() { case "$1" in yours) echo 0;; Learn) echo 1;; Cheap) echo 2;; Practice) echo 3;; "Single tier") echo 4;; Event) echo 5;; Hard) echo 6;; *) echo 7;; esac; }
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
             case "$rest" in '[Z') KEY=backtab;; '[A') KEY=up;; '[B') KEY=down;; '[C') KEY=right;; '[D') KEY=left;; '') KEY=esc;; *) KEY=other;; esac;;
    '') KEY=enter;; ' ') KEY=space;; $'\t') KEY=tab;; $'\004') KEY=quit;; *) KEY="$k";;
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
      d) if [ "$mode" = single ] && [ "${M_DEL[$cur]:-0}" = 1 ]; then M_IDX=$cur; return 2; fi;;
      esc|q|quit) return 1;;
    esac
  done
}

# --- the sub-menus
# The preset menu: grouped, and each one shows how hard, how long and how costly it is.
tui_pick_preset() {
  local p f g l c m d y lab rc rows dots
  while :; do
    rows=""
    for p in $(preset_names); do
      f="$(preset_file "$p")"; IFS='|' read -r g l c m d <<PM
$(preset_meta "$f")
PM
      case "$f" in "$PRESET_LOCAL"/*) g=yours;; esac
      rows="$rows$(group_rank "$g")|$g|$p|$l|$c|$m|$d|$([ "$g" = yours ] && echo 1 || echo 0)"$'\n'
    done
    M_LAB=(); M_TAG=(); M_COL=(); M_ON=(); PR_LIST=(); M_DEL=()
    while IFS='|' read -r _ g p l c m d y; do
      [ -z "$p" ] && continue
      PR_LIST+=("$p"); M_ON+=(0); M_COL+=(""); M_DEL+=("$y")
      case "$p" in tier-[0-9]*) lab="Tier ${p#tier-} only";; *) lab="$p";; esac
      dots="$(dots_text "${l:-0}")"; [ -n "$l" ] || dots="     "
      M_LAB+=("$(printf '%-11s %-24s %s' "$g" "$lab" "$d")")
      cost_txt=""; [ -n "$c" ] && cost_txt="\$${c#\$}"
      M_TAG+=("$(printf '%s %-9s %6s' "$dots" "$(friendly_min "$m")" "$cost_txt")")
    done <<PRESET_ROWS
$(printf '%s' "$rows" | sort -t'|' -k1,1n -s)
PRESET_ROWS
    ui_menu "Start from a preset" "difficulty, length, cost. It replaces your choices; change anything after. d deletes one of yours." single
    rc=$?
    [ "$rc" = 1 ] && return 1
    if [ "$rc" = 2 ]; then
      p="${PR_LIST[$M_IDX]}"
      if ui_yesno "Delete your preset $p?"; then "$REPO/scripts/range-select.sh" --delete-preset "$p" >/dev/null 2>&1; FLASH="deleted preset $p"; fi
      continue
    fi
    break
  done
  p="${PR_LIST[$M_IDX]}"
  reset_defaults; . "$(preset_file "$p")"; LOADED_PRESET="$p"
  [ -z "$RANGE_SCENARIOS" ] && RANGE_SCENARIOS="$RANGE_SCENARIO"; RANGE_SCENARIOS="$(scen_ids "$RANGE_SCENARIOS")"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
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
# --- the flow: five steps, one screen each. Rows are the things you can change on
#     that step; the explanation of the highlighted row is under the list. A meter
#     under the step bar (difficulty, length, cost) is live on every step.
STEP=1
STEP_NAME=("" "Start" "Scenarios" "How it runs" "What gets built" "Review")
STEP_INTRO=(""
  "Start from a preset (a saved set of choices), or keep what is selected and move on. You can change everything afterwards."
  "Pick the tiers to run. Each tier plants a different kind of problem for Blue. Stack several and they all run together."
  "How long it runs, and who plays red and gold: the range itself, or people."
  "The boxes to build and how hard red hits. Anything another choice needs is switched on for you."
  "Check it over. Save it as a preset to reuse, then build.")
rate_word() { case "$1" in 1) echo "Easy";; 2) echo "Easy-Medium";; 3) echo "Medium";; 4) echo "Medium-Hard";; 5) echo "Hard";; *) echo "";; esac; }
# 3.0 -> "●●●○○" (plain # and - when the terminal is not UTF-8)
dots_text() { # level (1-5, may be 2.5)
  local n i out="" on="●" off="○"; n="${1%%.*}"; case "$1" in *.[5-9]) n=$((n + 1));; esac
  [ "$G_OK" = "+" ] && { on="#"; off="-"; }
  case "$n" in ''|*[!0-9]*) n=0;; esac; [ "$n" -gt 5 ] && n=5
  for ((i=1; i<=5; i++)); do [ "$i" -le "$n" ] && out="$out$on" || out="$out$off"; done
  echo "$out"
}
cost_dollars() { cost_line | sed -n 's/^[^$]*\(\$[0-9][0-9.,]*\).*/\1/p' | head -1; }
# what each scenario of the chosen setup is like, read once
tui_load_scenarios() {
  local c f d about focus lim needs n
  SCN_ID=(); SCN_NUM=(); SCN_RATE=(); SCN_FOCUS=(); SCN_LEN=(); SCN_ABOUT=(); SCN_NEEDS=()
  for c in $(scenarios "$RANGE_SETUP"); do
    f="$REPO/setups/$RANGE_SETUP/scenarios/$c/scenario.env"
    IFS='|' read -r d about focus lim needs <<SCN_VARS
$( . "$f"; echo "${DIFFICULTY:-}|${SCENARIO_ABOUT:-${SCENARIO_BLURB:-}}|${SCENARIO_FOCUS:-}|${TIME_LIMIT_MIN:-}|${NEEDS:-}" )
SCN_VARS
    SCN_ID+=("$c"); n="${c#tier-}"; [ "$n" = "$c" ] && n="-"; SCN_NUM+=("$n")
    SCN_RATE+=("$(rate_word "$d")"); SCN_ABOUT+=("$about"); SCN_FOCUS+=("$focus"); SCN_LEN+=("$lim"); SCN_NEEDS+=("$needs")
  done
}
tui_needs_words() { # NEEDS list -> "Caldera, Beacons"
  local n out=""; for n in $1; do out="${out:+$out, }$(opt_field "$n" 3)"; done; echo "$out"
}
# rows of the current step (R_T type, R_K key, R_L label, R_RED red-behaviour flag)
radd() { [ "$1" = "$STEP" ] || return 0; R_T+=("$2"); R_K+=("$3"); R_L+=("$4"); R_RED+=("${5:-0}"); }
tui_rows() {
  local k i
  R_T=(); R_K=(); R_L=(); R_RED=()
  [ "$(setups | wc -l | tr -d ' ')" -gt 1 ] && radd 1 setup "" "Setup (the network)"
  radd 1 preset "" "Preset"
  for ((i=0; i<${#SCN_ID[@]}; i++)); do radd 2 scn "${SCN_ID[$i]}" "${SCN_ID[$i]}"; done
  radd 3 practice "" "Practice length"; radd 3 grace "" "Grace period"
  for k in $TIME_KEYS; do radd 3 tim "$k" "$(set_field "$k" 3 | sed 's/ (.*//')"; done
  radd 3 red "" "Red team"
  case "$(red_mode)" in
    mixed) for k in $RED_WORK; do radd 3 topt "$k" "$(opt_field "$k" 3)"; done
           radd 3 tset RED_TIMED_HITS "$(set_field RED_TIMED_HITS 3)";;
    manual) radd 3 topt ENABLE_CALDERA "Give red a Caldera server";;
  esac
  radd 3 gold "" "Gold team"
  for k in $GOLD_OPTS; do radd 3 topt "$k" "$(opt_field "$k" 3)"; done
  if [ "$(gold_mode)" = mixed ]; then
    for k in $GOLD_WORK; do
      [ "$k" = HD_AUTO_RECOVERY ] && [ "$(getv ENABLE_RECOVERY)" != 1 ] && continue   # no desk, nothing to fix
      radd 3 tset "$k" "$(set_field "$k" 3)"
    done
  fi
  for k in $(opt_keys); do
    in_list "$k" "$TEAM_KEYS" && continue   # shown on step 3
    if is_red "$k"; then radd 4 opt "$k" "$(opt_field "$k" 3)" 1; else radd 4 opt "$k" "$(opt_field "$k" 3)" 0; fi
  done
  radd 4 plants "" "Individual plants and hits"; radd 4 web "" "Web vulnerability extras"
  for k in $(set_keys); do
    in_list "$k" "RED_MODE GOLD_MODE RED_TIMED_HITS $GOLD_WORK $TIME_KEYS" && continue   # on step 3
    case "$k" in SO_*) [ "$(getv ENABLE_SO)" = 1 ] || continue;; esac   # only once Security Onion is on
    case "$k" in SO_AGENT_URL) [ "$(getv SO_MODE)" = agent ] || continue;; SO_SYSLOG_PORT) [ "$(getv SO_MODE)" = syslog ] || continue;; esac
    case "$k" in SO_MODE|SO_AGENT_URL|SO_SYSLOG_PORT) [ "$(getv SO_CLIENTS)" = install ] || continue;; esac
    radd 4 set "$k" "$(set_field "$k" 3 | sed 's/ (.*//')"
  done
  radd 5 save "" "Save as a preset"; radd 5 build "" "Build the range"
  NROWS=${#R_T[@]}; [ "$CUR" -ge "$NROWS" ] && CUR=$((NROWS - 1)); [ "$CUR" -lt 0 ] && CUR=0
  return 0
}
# rows come and go with some switches (Security Onion, the red and gold modes), so rebuild the list when they change
tui_rows_if_changed() {
  local sig="$STEP$(getv ENABLE_SO)$(getv SO_CLIENTS)$(getv SO_MODE)$(getv RED_MODE)$(getv GOLD_MODE)$(getv ENABLE_RECOVERY)"
  [ "$sig" = "${ROWS_SIG:-}" ] && return 0
  ROWS_SIG="$sig"; tui_rows; return 0
}
tui_goto() { STEP="$1"; CUR=0; TOP=0; ROWS_SIG=""; tui_rows_if_changed; FLASH=""; }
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
  local t="${R_T[$CUR]}" k="${R_K[$CUR]}" before spec cands c idx cnt v need keep="" x
  case "$t" in setup|preset|scn|practice|grace|plants|web|save|build) [ "$1" = -1 ] && return 0;; esac   # these open something or toggle: left does nothing
  case "$t" in
    setup) tui_pick_setup && { tui_load_scenarios; ROWS_SIG=""; tui_rows_if_changed; };;
    preset) tui_pick_preset;;
    scn)
      before="$(opt_snapshot)"
      if in_list "$k" "$RANGE_SCENARIOS"; then
        if [ "$(echo $RANGE_SCENARIOS | wc -w | tr -d ' ')" -le 1 ]; then FLASH="keep at least one tier selected"; return 0; fi
        RANGE_SCENARIOS="$(for x in $RANGE_SCENARIOS; do [ "$x" = "$k" ] || printf '%s ' "$x"; done)"; RANGE_SCENARIOS="${RANGE_SCENARIOS% }"
      else RANGE_SCENARIOS="${RANGE_SCENARIOS:+$RANGE_SCENARIOS }$k"; fi
      RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
      for x in $PLANTS_OFF; do case " $RANGE_SCENARIOS " in *" ${x%%:*} "*) keep="${keep:+$keep }$x";; esac; done; PLANTS_OFF="$keep"
      enforce; flash_changes "" "$before"; DIRTY=1;;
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
      if [ "$(getv "$k")" = 0 ]; then eval "$k=1"; else eval "$k=0"; fi; DIRTY=1;;
    opt|topt)
      before="$(opt_snapshot)"
      if [ "$(getv "$k")" = 1 ]; then eval "$k=0"; cascade_off; enforce; else eval "$k=1"; enforce; fi
      flash_changes "$k" "$before"
      [ "$(echo "$before" | tr ' ' '\n' | sed -n "s/^$k=//p")" = "$(getv "$k")" ] && FLASH="$(opt_field "$k" 3) is required by the selected scenarios"
      DIRTY=1;;
    grace) tui_pick_time grace;;
    practice) tui_pick_time practice;;
    plants) tui_pick_plants;;
    web) tui_pick_web;;
    save)
      ui_ask "Name for this preset (letters, digits, - and _)" "${LOADED_PRESET_LOCAL:-}"
      [ -z "$ASK" ] && return 0
      if save_preset "$ASK"; then LOADED_PRESET="$ASK"; LOADED_PRESET_LOCAL="$ASK"; FLASH="saved preset $ASK. It is now listed under Start, as one of yours"; else FLASH="$SAVE_ERR"; fi;;
    build)
      diagnose
      if [ -n "$D_ERR" ]; then FLASH="fix the errors above before building"
      elif ui_yesno "Build the range with these choices?"; then BUILD_NOW=1; fi;;
    set|tim)
      spec="$(set_field "$k" 4)"; cands=""
      case "$spec" in
        file) cands="$(ls "$REPO/setups/$RANGE_SETUP/runsheets/" 2>/dev/null | sed -n 's/\.tsv$//p' | tr '\n' '|')"; cands="|${cands%|}";;
        int|int:*|ip|url|teams|"") ;;
        *) cands="$(echo "$spec" | tr ',' '|')";;
      esac
      if [ -n "$cands" ]; then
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
  local t="${R_T[$CUR]}" k="${R_K[$CUR]}" p need="" d i
  case "$t" in
    setup) HINT="The network and company the scenarios run in. Enter to choose.";;
    preset) HINT="A saved set of choices for every step, with its difficulty, length and cost. Enter to pick one. It replaces what you have chosen so far; you can still change anything after.";;
    scn) for ((i=0; i<${#SCN_ID[@]}; i++)); do [ "${SCN_ID[$i]}" = "$k" ] && break; done
         HINT="${SCN_ABOUT[$i]}"; need="$(tui_needs_words "${SCN_NEEDS[$i]}")"; [ -n "$need" ] && HINT="$HINT  Needs: $need (switched on for you)."
         HINT="$HINT  Space to add or remove.";;
    red) case "$(red_mode)" in
      auto) HINT="Automated: Caldera plants footholds at build, then attacks on a timer. Nobody has to be there. Left/right to change.";;
      mixed) HINT="Mixed: your red team plays. The rows below are what still happens without them.";;
      manual) HINT="People only: no footholds, no timers; red fires hits with event-start.sh --fire. Below: keep a Caldera server, or not.";; esac;;
    gold) case "$(gold_mode)" in
      auto) HINT="Automated: the help desk answers every ticket. Nobody on Gold has to watch it. Left/right to change.";;
      mixed) HINT="Mixed: someone on Gold works the queue. The rows below are what the desk still does.";;
      manual) HINT="People only: every ticket waits for a person on Gold.";; esac;;
    tset) d="$(set_value_help "$k" "$(getv "$k")")"; HINT="${d:-$(set_field "$k" 3)}";;
    topt|opt) _field OPT_K OPT_ROW "$k" 4; d="$REPLY"
         for p in $(opt_field "$k" 5); do eval "[ \"\${$p:-0}\" = 1 ]" || { _field OPT_K OPT_ROW "$p" 3; need="${need:+$need, }$REPLY"; }; done
         HINT="$d${need:+  Needs: $need (switched on for you).}";;
    grace) HINT="Quiet minutes after handover before the first attack. Suggested follows the scenarios and shrinks with a short practice: ${REC_GRACE:-?} min here.";;
    practice) if [ "${CONDENSED:-0}" = 1 ]; then HINT="Shorter than the scenarios (${LIMIT_MIN} min): condensed, every event still happens, closer together."
              else HINT="How long the practice runs once players sit down. Enter to choose."; fi;;
    plants) HINT="Switch single plants and hits on or off for the chosen scenarios.";;
    web) HINT="Choose exactly which web bugs the site has, instead of each scenario's own set.";;
    save) HINT="Keeps every choice you made under a name, so next time you can start from it on step 1. Your presets stay on this computer.";;
    build) HINT="Saves the choices and starts the build (about 20 minutes). You are asked once more before anything is built.";;
    set|tim) _field SET_K SET_ROW "$k" 3; HINT="$REPLY  [$(spec_words "$(set_field "$k" 4)")]"
         d="$(set_value_help "$k" "$(getv "$k")")"; [ -n "$d" ] && HINT="$(getv "$k"): $d";;
  esac
}
tui_checks() { # up to 4 lines of live feedback
  local shown=0 line n
  if [ -n "$D_ERR" ]; then while IFS= read -r line; do [ "$shown" -lt 4 ] && ui_ln " ${RED}${B}${G_ERR} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<CHK_E
$D_ERR
CHK_E
  fi
  if [ "$(getv ENABLE_DESTRUCTIVE)" = 1 ] && [ "$shown" -lt 4 ]; then
    n="${HITS_N:-0}"; ui_ln " ${RED}${G_WARN} Destructive red is ON: $n hits can take services down (you type yes to confirm)${Z}"; shown=$((shown + 1)); fi
  if [ -n "$D_WARN" ]; then while IFS= read -r line; do [ "$shown" -lt 4 ] && ui_ln " ${YEL}${G_WARN} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<CHK_W
$D_WARN
CHK_W
  fi
  if [ -z "$D_ERR" ] && [ "$shown" -lt 4 ]; then ui_ln " ${GRN}${G_OK} Ready to build${Z}"; shown=$((shown + 1)); fi
  if [ -n "$D_NOTE" ] && [ "$shown" -lt 4 ]; then while IFS= read -r line; do [ "$shown" -lt 4 ] && ui_ln " ${D}${G_DOT} ${line:0:$((W - 6))}${Z}" && shown=$((shown + 1)); done <<CHK_N
$D_NOTE
CHK_N
  fi
}
tui_steps_bar() {
  local i bar=""
  for i in 1 2 3 4 5; do
    if [ "$i" = "$STEP" ]; then bar="$bar${INV}${B} $i ${STEP_NAME[$i]} ${Z} "; else bar="$bar${D} $i ${STEP_NAME[$i]} ${Z} "; fi
  done
  ui_ln "$bar"
}
# the same three things on every step: how hard, how long, what it costs
tui_meter() {
  local lv="${LEVEL_AVG:-?}" word="" n
  case "$lv" in [0-9]*) n="${lv%%.*}"; case "$lv" in *.[5-9]) n=$((n + 1));; esac; word="$(rate_word "$n")";; esac
  ui_ln " ${B}Difficulty${Z} ${YEL}$(dots_text "$lv")${Z} ${word}   ${B}Length${Z} $(friendly_min "$PRACTICE_MIN")   ${B}Cost${Z} ${METER_COST:-?}${D}  (hourly boxes plus the build)${Z}"
}
tui_review_text() { # the plain-words summary shown on step 5
  local k on="" red="" sc i n sl=""
  for sc in $RANGE_SCENARIOS; do for ((i=0; i<${#SCN_ID[@]}; i++)); do [ "${SCN_ID[$i]}" = "$sc" ] && { n="${SCN_NUM[$i]}"; [ "$n" = "-" ] && n=baseline || n="tier $n"; sl="${sl:+$sl, }$n (${SCN_RATE[$i]:-no rating})"; }; done; done
  ui_ln "  ${B}Scenarios${Z}   ${sl:0:$((W - 16))}"
  ui_ln "  ${B}Timing${Z}      practice $(friendly_min "$PRACTICE_MIN")$([ "${CONDENSED:-0}" = 1 ] && echo " (condensed)"), $( [ "$(getv ENABLE_ATTACKS)" = 1 ] && echo "grace ${EFF_GRACE} min, attacks about every ${ATTACK_IV} min" || echo "no scheduled attacks")"
  ui_ln "  ${B}People${Z}      red: $(mode_word "$(red_mode)"), gold: $(mode_word "$(gold_mode)")"
  for k in $(opt_keys); do [ "$(getv "$k")" = 1 ] || continue; if is_red "$k"; then red="${red:+$red, }$(opt_field "$k" 3)"; else on="${on:+$on, }$(opt_field "$k" 3)"; fi; done
  ui_ln "  ${B}Built${Z}       ${on:0:$((W - 16))}"
  if [ -n "$red" ]; then ui_ln "  ${B}Red hits${Z}    ${RED}${red:0:$((W - 16))}${Z}"; else ui_ln "  ${B}Red hits${Z}    ${D}none: planted weaknesses only${Z}"; fi
  ui_ln ""
}
tui_draw() {
  local i k v c vis w lab val box cur line h n rate fx
  ui_size; w=$((W - 2)); OUT=""; NL_COUNT=0
  if [ "${DIRTY:-1}" = 1 ]; then
    diagnose; HITS_N="$(hits_list | grep -c .)"; METER_COST="$(cost_dollars)"; DIRTY=0
  fi
  ui_ln "${B}${CYN} CYBER RANGE${Z}${D}  build selector${Z}"
  tui_steps_bar
  tui_meter
  ui_ln "${D}${RULE}${Z}"
  while IFS= read -r h; do ui_ln " ${D}${h}${Z}"; done <<TUI_INTRO
$(printf '%s' "${STEP_INTRO[$STEP]}" | fold -s -w $((w - 2)) | head -2)
TUI_INTRO
  ui_ln ""
  [ "$STEP" = 5 ] && tui_review_text
  # room left for the rows: the screen minus everything drawn around them
  vis=$((ROWS - NL_COUNT - 13)); [ "$vis" -lt 4 ] && vis=4
  [ "$CUR" -lt "$TOP" ] && TOP=$CUR
  [ "$CUR" -ge $((TOP + vis)) ] && TOP=$((CUR - vis + 1))
  i=$TOP
  while [ "$i" -lt "$NROWS" ] && [ "$i" -lt $((TOP + vis)) ]; do
    cur="  "; [ "$i" = "$CUR" ] && cur="${CYN}${G_CUR}${Z} "
    k="${R_K[$i]}"; lab="${R_L[$i]}"
    case "${R_T[$i]}" in
      scn) for ((n=0; n<${#SCN_ID[@]}; n++)); do [ "${SCN_ID[$n]}" = "$k" ] && break; done
        if in_list "$k" "$RANGE_SCENARIOS"; then box="[x]"; else box="[ ]"; fi
        if [ "${SCN_NUM[$n]}" = "-" ]; then lab="Baseline"; else lab="Tier ${SCN_NUM[$n]}"; fi
        rate="${SCN_RATE[$n]:-}"; fx="${SCN_FOCUS[$n]:-}"
        printf -v line '%-8s %-12s %-*s %s' "$lab" "$rate" $((w - 52)) "${fx:0:$((w - 52))}" "$(friendly_min "${SCN_LEN[$n]:-0}")"
        if in_list "$k" "$RANGE_SCENARIOS"; then ui_ln " ${cur}${GRN}${box}${Z} ${B}${line:0:$((w - 8))}${Z}"; else ui_ln " ${cur}${D}${box} ${line:0:$((w - 8))}${Z}"; fi;;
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
      preset) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${LOADED_PRESET:-none loaded}${Z} ${D}${G_ARR} enter to choose one${Z}";;
      grace) if [ "$GRACE_TYPED" = 1 ]; then val="${GRACE_MIN} min"; else val="${EFF_GRACE} min ${D}(suggested)${Z}${B}"; fi
        [ "$(getv ENABLE_ATTACKS)" = 1 ] || val="${D}not used: scheduled attacks are off${Z}${B}"
        printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}${val}${Z}";;
      practice) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${B}$(friendly_min "$PRACTICE_MIN")${Z}${D}$([ "${CONDENSED:-0}" = 1 ] && echo " (condensed to fit)")  ${G_ARR} enter to change${Z}";;
      plants|web) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${line} ${D}${G_ARR} enter to open${Z}";;
      save) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${B}${line}${Z} ${D}${G_ARR} name it and keep it${Z}";;
      build) printf -v line '%-26s' "$lab"; ui_ln " ${cur}${GRN}${B}${line}${Z} ${D}${G_ARR} enter${Z}";;
      set|tim) eval "val=\${$k:-}"; [ -z "$val" ] && val="(none)"
        printf -v line '%-42s' "${lab:0:42}"; ui_ln " ${cur}${line} ${B}${val:0:16}${Z}";;
    esac
    i=$((i + 1))
  done
  [ "$NROWS" -gt "$vis" ] && ui_ln "${D}   rows $((TOP + 1))-$((i)) of $NROWS ${G_DOT} scroll with up/down${Z}"
  ui_ln ""
  tui_checks
  tui_hint
  while IFS= read -r h; do ui_ln "${CYN} ${h}${Z}"; done <<TUI_HINT
$(printf '%s' "$HINT" | fold -s -w $((w - 2)) | head -3)
TUI_HINT
  [ -n "$FLASH" ] && { ui_ln "${YEL} ${G_ARR} ${FLASH}${Z}"; }
  ui_ln "${D} up/down move ${G_DOT} enter/space change ${G_DOT} n next step ${G_DOT} b back ${G_DOT} 1-5 jump ${G_DOT} ? help ${G_DOT} q quit${Z}"
  ui_paint
}
tui_help() {
  OUT=""; NL_COUNT=0
  ui_ln "${B}Help${Z}"; ui_ln "${D}${RULE}${Z}"
  ui_ln " The build is five steps: Start, Scenarios, How it runs, What gets built, Review."
  ui_ln " Each step lists what you can change; the line under the list explains the one you are on."
  ui_ln " The bar at the top always shows how hard, how long and how costly the build is right now."
  ui_ln ""
  ui_ln " up/down or j/k   move                n or Tab        next step"
  ui_ln " space / enter    change or open row  b or Shift-Tab  previous step"
  ui_ln " left/right       cycle red and gold  1 2 3 4 5       jump to a step"
  ui_ln " q                quit, nothing saved"
  ui_ln ""
  ui_ln " ${B}Reading the screen${Z}"
  ui_ln " ${G_OK} ready, ${G_WARN} warning (you can still build), ${G_ERR} error (fix before building)"
  ui_ln " Red rows are the red-team behaviour switches. All are off by default:"
  ui_ln " with them off a build only plants things and nothing goes down."
  ui_ln " Changes that switch other options on or off are reported in yellow."
  ui_ln ""; ui_ln "${D}any key to go back${Z}"
  ui_paint; ui_key
}
pick_tui() {
  ui_enter
  tui_load_scenarios
  BUILD_NOW=0; DIRTY=1; FLASH=""; ROWS_SIG=""; CUR=0; TOP=0; STEP=1; tui_rows_if_changed
  while :; do
    tui_draw; FLASH=""
    ui_key
    case "$KEY" in
      up|k) [ "$CUR" -gt 0 ] && CUR=$((CUR - 1));;
      down|j) [ "$CUR" -lt $((NROWS - 1)) ] && CUR=$((CUR + 1));;
      space|enter|right) tui_row_act 1; tui_rows_if_changed
        if [ "$BUILD_NOW" = 1 ]; then ui_leave; cascade_off; enforce; return 0; fi;;
      left) tui_row_act -1; tui_rows_if_changed;;
      n|N|tab) [ "$STEP" -lt 5 ] && tui_goto $((STEP + 1));;
      b|B|backtab) [ "$STEP" -gt 1 ] && tui_goto $((STEP - 1));;
      [1-5]) tui_goto "$KEY";;
      '?'|h) tui_help;;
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
      int|int:*|teams|"")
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
