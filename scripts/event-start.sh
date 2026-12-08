#!/usr/bin/env bash
# event-start.sh - set T0 (handover) for a competition-mode build and arm the clock.
#
# Timed plants read their fire time from a read-only clock file served on the
# Caldera box (http://10.0.30.20:8899/clock/<trigger>), so NOTHING is written on
# a blue box at handover (no organizer SSH login for Blue to find, and the
# on-box evidence stamps keep their build-time dates). This script:
#   * records T0 and, for each trigger/hit in the runsheet, writes T0 + offset
#     into its clock file on the Caldera box (disarmed triggers get 9999999999);
#   * installs a tiny read-only HTTP server for /opt/caldera/clock (idempotent);
#   * re-bases the inject release times on T0 (seed-injects.sh --start);
#   * starts Caldera on the same clock: the runsheet's `caldera` rows become
#     one-shot operations at T0 + offset (transient systemd timers, `systemd-run --on-active`:
#     https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html, on the Caldera
#     box); with no caldera rows the rotation timer is restarted at T0 with
#     the grace period and an interval sized to the practice length.
# It does NOT itself deliver any hit; the implants and Caldera abilities (the
# payload side) read the clock and decide whether their door is still open.
#
#   scripts/event-start.sh                 # T0 = now, from the saved selection's runsheet
#   scripts/event-start.sh --at '2026-03-20 09:00'   # schedule a future T0
#   scripts/event-start.sh --fire leaver-bomb        # set one trigger's clock to now
#   scripts/event-start.sh --disarm leaver-bomb      # set one trigger's clock to never
#   scripts/event-start.sh --show                    # print the clock as wall-clock times
#   scripts/event-start.sh --end                     # stop red now: no more attacks, every trigger disarmed
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO"
export AWS_PAGER=""
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
SETUP="${RANGE_SETUP:-acme}"
RANGE_SCENARIOS="${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}"
GRACE_MIN="${GRACE_MIN:-10}"
# Practice length in minutes (written by range-select.sh). 0 = unlimited:
# every runsheet row is armed at its own offset. When the runsheet runs longer
# than the practice, SCHEDULE_FIT decides:
#   fit (default)  condensed: every offset is scaled so the last row lands at
#                  90% of the practice (a 5 h runsheet in 1 h fires ~5x sooner)
#   cut            rows past T+PRACTICE_MIN are disarmed and dropped
# Injects released after the practice are not seeded either way.
PRACTICE_MIN="${PRACTICE_MIN:-0}"
SCHEDULE_FIT="${SCHEDULE_FIT:-fit}"
. "$REPO/scripts/range-timing.sh"
NEVER=9999999999
CALDERA_IP=10.0.30.20

AT=""; FIRE=""; DISARM=""; SHOW=0; END=0
while [ $# -gt 0 ]; do case "$1" in
  --at) AT="$2"; shift;; --fire) FIRE="$2"; shift;; --disarm) DISARM="$2"; shift;;
  --show) SHOW=1;; --end) END=1;; -h|--help) sed -n 2,20p "$0"; exit 0;;
  *) echo "unknown option: $1" >&2; exit 2;; esac; shift; done

KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
[ -n "$BASTION" ] || { echo "no bastion IP: set BASTION_HOST or run terraform output" >&2; exit 1; }
KH="$(mktemp)"; MUXD="$(mktemp -d)"; trap 'rm -rf "$KH" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
cal()   { ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$CALDERA_IP" "$@"; }
calin() { ssh    "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$CALDERA_IP" "$@"; }

ensure_clock_server() {
  # read-only static server; idempotent. The plants ask for /clock/<trigger>, so the server
  # root is a small directory holding only a `clock` link to the clock files (serving
  # /opt/caldera itself would expose the Caldera install). The files have no extension, which
  # python serves as application/octet-stream; Windows PowerShell then returns the body as
  # bytes and the plants' .Trim() fails, so the handler below answers text/plain. It also refuses
  # directory listings: GET /clock/ must not hand a Blue player the whole schedule.
  cal 'sudo install -d -m 755 /opt/caldera/clock /opt/caldera/www && sudo ln -sfn /opt/caldera/clock /opt/caldera/www/clock && \
    printf "import functools, http.server, sys\nclass H(http.server.SimpleHTTPRequestHandler):\n    extensions_map = dict(http.server.SimpleHTTPRequestHandler.extensions_map, **{\"\": \"text/plain\"})\n    def list_directory(self, path):\n        self.send_error(404)\n    def log_message(self, *a): pass\nhttp.server.ThreadingHTTPServer((sys.argv[1], 8899), functools.partial(H, directory=\"/opt/caldera/www\")).serve_forever()\n" | sudo tee /opt/caldera/clock-server.py >/dev/null && \
    printf "[Unit]\nDescription=Range trigger clock (read-only)\nAfter=network.target\n[Service]\nExecStart=/usr/bin/python3 /opt/caldera/clock-server.py '"$CALDERA_IP"'\nRestart=always\n[Install]\nWantedBy=multi-user.target\n" | sudo tee /etc/systemd/system/range-clock.service >/dev/null && \
    sudo systemctl daemon-reload && sudo systemctl enable range-clock.service >/dev/null 2>&1 && sudo systemctl restart range-clock.service; true'
}
write_clock() { # name epoch
  cal "sudo install -d -m 755 /opt/caldera/clock && printf '%s\n' '$2' | sudo tee /opt/caldera/clock/$1 >/dev/null"
}

# --- Caldera schedule helpers -------------------------------------------------
# A runsheet `caldera` row names an adversary. Rows for an adversary that
# belongs only to an unselected scenario are skipped.
adv_unselected() { # name -> 0 if some NOT-selected scenario owns this adversary
  local name="$1" d sc a one
  for d in "$REPO/setups/$SETUP"/scenarios/*/; do
    sc="$(basename "$d")"; [ -f "$d/scenario.env" ] || continue
    case " $RANGE_SCENARIOS " in *" $sc "*) continue;; esac
    a="$( unset CALDERA_ADVERSARIES; . "$d/scenario.env"; echo "${CALDERA_ADVERSARIES:-}" )"   # unset: don't inherit the selection's union
    oldIFS=$IFS; IFS=','; for one in $a; do one="$(echo "$one" | xargs)"; [ "$one" = "$name" ] && { IFS=$oldIFS; return 0; }; done; IFS=$oldIFS
  done
  return 1
}
# Rotation interval, same formula as provision/caldera.sh: the range.env value
# is only the default; with a practice length every adversary runs about once;
# both are scaled by TEMPO_PCT (difficulty: harder = shorter), minimum 5 min.
rotation_interval() { # -> minutes
  local base n
  base="$(sed -n 's/^CALDERA_ATTACK_INTERVAL_MIN=//p' "$REPO/provision/range.env" | head -1)"; base="${base:-20}"
  n="$(echo "${CALDERA_ADVERSARIES:-Discovery}" | tr ',' '\n' | grep -c '[^[:space:]]')"
  range_interval "$PRACTICE_MIN" "$GRACE_MIN" "$n" "${TEMPO_PCT:-100}" "$base"
}
# Runsheet operations are real unit files (not systemd-run transients) so a reboot of the
# Caldera box does not lose the rest of the schedule; a time already past runs at boot.
caldera_stop_ops() { cal "sudo systemctl stop 'range-op-*.timer' 2>/dev/null; sudo rm -f /etc/systemd/system/range-op-*.timer /etc/systemd/system/range-op-*.service; sudo systemctl daemon-reload; true" || true; }
caldera_schedule_op() { # name at_epoch tmin
  local name="$1" at="$2" unit when now
  case "$name" in *[!A-Za-z0-9\ _-]*|'') echo "  skip caldera row with odd name: $name" >&2; return 1;; esac
  now="$(date +%s)"; [ "$at" -le "$now" ] && at=$(( now + 2 ))
  when="$(date -u -r "$at" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -d "@$at" '+%Y-%m-%d %H:%M:%S')"
  unit="range-op-$3-$(echo "$name" | tr 'A-Z ' 'a-z-')"   # the offset keeps two rows for one adversary apart
  # --wait: if an earlier operation is still running, retry for up to 25 min instead of dropping this one
  calin "sudo bash -s" <<REMOTE
cat > /etc/systemd/system/$unit.service <<UNIT
[Unit]
Description=Caldera operation $name
[Service]
Type=oneshot
EnvironmentFile=/etc/caldera-attack.env
ExecStart=/usr/bin/python3 /opt/caldera/attack.py --wait 25 '$name'
UNIT
cat > /etc/systemd/system/$unit.timer <<UNIT
[Unit]
Description=Caldera operation $name
[Timer]
OnCalendar=$when UTC
AccuracySec=1s
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && systemctl enable --now $unit.timer >/dev/null 2>&1
REMOTE
}
# Restart the rotation timer so the grace period counts from T0 (plus the wait
# if T0 is in the future), at the adaptive interval.
caldera_rearm_rotation() {
  local iv delay
  [ "${ENABLE_ATTACKS:-1}" = 1 ] && [ "${ENABLE_CALDERA:-1}" = 1 ] || { echo "  caldera rotation: attacks off, nothing to start"; return 0; }
  iv="$(rotation_interval)"; delay=$(( (T0 - $(date +%s)) / 60 )); [ "$delay" -lt 0 ] && delay=0; delay=$(( delay + GRACE_MIN ))
  # several Blue teams: each team's own timer runs at the interval over its pressure (scripts/lib-teams.sh); team 1's is the main timer
  local base_iv="$iv" tp=""
  if [ -f "$REPO/scripts/lib-teams.sh" ]; then
    . "$REPO/scripts/lib-teams.sh"
    if [ "$(team_count)" -gt 1 ]; then
      local n i=0 tv; n="$(team_count)"
      for k in $(team_ids); do
        tv="$(team_interval "$base_iv" "$(team_pressure "$k")" "$n" "${CALDERA_OP_MIN:-2}" "${CALDERA_PARALLEL_OPS:-4}")"
        tp="$tp $k:$(team_pressure "$k"):$tv:$(team_offset "$tv" "$n" "$i")"; i=$((i+1))
      done
      iv="$(team_interval "$base_iv" "$(team_pressure 1)" "$n" "${CALDERA_OP_MIN:-2}" "${CALDERA_PARALLEL_OPS:-4}")"
    fi
  fi
  calin "sudo bash -s" <<REMOTE || { echo "  caldera rotation: could not re-arm the timer (is the Caldera box up?)" >&2; return 1; }
test -f /etc/systemd/system/caldera-attack.service || { echo "no caldera-attack.service on the box" >&2; exit 1; }
sed -i 's|attack.py --next|attack.py --wait 10 --next|' /etc/systemd/system/caldera-attack.service
cat > /etc/systemd/system/caldera-attack.timer <<TIMER
[Unit]
Description=Scheduled Caldera attacks
[Timer]
AccuracySec=1s
OnActiveSec=${delay}min
OnUnitActiveSec=${iv}min
[Install]
WantedBy=timers.target
TIMER
systemctl daemon-reload
systemctl enable caldera-attack.timer >/dev/null 2>&1
systemctl restart caldera-attack.timer
for e in $tp; do
  IFS=: read -r k p v o <<<"\$e"; [ "\$k" = 1 ] && continue
  [ -f /etc/systemd/system/caldera-attack-t\$k.service ] || continue
  printf '[Unit]\\nDescription=Scheduled Caldera attacks (Blue team %s, pressure %s)\\n[Timer]\\nAccuracySec=1s\\nOnActiveSec=%smin\\nOnUnitActiveSec=%smin\\n[Install]\\nWantedBy=timers.target\\n' "\$k" "\$p" "\$(( $delay + o ))" "\$v" > /etc/systemd/system/caldera-attack-t\$k.timer
  systemctl daemon-reload; systemctl enable caldera-attack-t\$k.timer >/dev/null 2>&1; systemctl restart caldera-attack-t\$k.timer
done
REMOTE
  echo "  caldera rotation: first attack ${delay} min from now, then every ${iv} min"
}

# End of the event: no new attacks, no re-hits. Stops the rotation and every operation timer and
# sets every clock file to never. It does not undo anything a hit already did, and it does not
# stop the range: destroy it with scripts/range-down.sh when you are done.
END_CMD='systemctl stop caldera-attack.timer range-end.timer "range-op-*.timer" 2>/dev/null; systemctl disable caldera-attack.timer >/dev/null 2>&1; for f in /opt/caldera/clock/*; do [ -f "$f" ] && printf "9999999999\n" > "$f"; done; true'
if [ "$END" = 1 ]; then
  cal "sudo bash -c '$END_CMD'" && echo "event ended: attacks stopped, every trigger disarmed. Destroy the range with scripts/range-down.sh when you are done." || { echo "could not reach the Caldera box" >&2; exit 1; }
  exit 0
fi
# single-trigger operations
# a typo must not "arm" a trigger nothing reads: only names the selection (or the runsheet) declares
known_triggers() {
  local sc
  for sc in $RANGE_SCENARIOS; do
    [ -f "$REPO/setups/$SETUP/scenarios/$sc/plants.tsv" ] && awk -F'|' '!/^#/ && ($2=="hit"||$2=="trigger"){print $1}' "$REPO/setups/$SETUP/scenarios/$sc/plants.tsv"
  done
  echo event-start
  [ -n "${RUNSHEET:-}" ] && [ -f "$REPO/setups/$SETUP/runsheets/$RUNSHEET.tsv" ] && awk -F'|' '!/^#/ && ($2 ~ /trigger|hit/){gsub(/ /,"",$3); print $3}' "$REPO/setups/$SETUP/runsheets/$RUNSHEET.tsv"
}
check_trigger() { # name -> exit 2 with the valid list when unknown
  case "$1" in *[!A-Za-z0-9_-]*|'') echo "not a trigger name: $1" >&2; exit 2;; esac
  local all; all="$(known_triggers | sort -u)"   # a variable, not grep -q on a pipe: pipefail would turn grep's early exit into a failure
  printf '%s\n' "$all" | grep -qx "$1" && return 0
  echo "unknown trigger '$1' for this selection ($RANGE_SCENARIOS). Valid names:" >&2
  printf '%s\n' "$all" | sed 's/^/  /' >&2; exit 2
}
if [ -n "$FIRE" ];  then check_trigger "$FIRE"; ensure_clock_server; write_clock "$FIRE" "$(date +%s)"; echo "armed $FIRE to fire now"; exit 0; fi
if [ -n "$DISARM" ]; then check_trigger "$DISARM"; ensure_clock_server; write_clock "$DISARM" "$NEVER"; echo "disarmed $DISARM"; exit 0; fi
if [ "$SHOW" = 1 ]; then
  echo "Clock on $CALDERA_IP:"; cal 'for f in /opt/caldera/clock/*; do [ -f "$f" ] && printf "  %-22s %s\n" "$(basename "$f")" "$(cat "$f")"; done' 2>/dev/null \
    | while read -r name epoch; do
        case "$epoch" in ''|"$NEVER") when="disarmed";;
          *[!0-9]*) when="$epoch";;
          *) now="$(date +%s)"; d=$(( epoch - now ))
             if [ "$d" -gt 0 ]; then st="due in $(( d / 60 )) min $(( d % 60 )) s"; else st="clock passed $(( -d / 60 )) min ago (fired if its door was open)"; fi
             when="$(date -r "$epoch" '+%F %T' 2>/dev/null || echo "$epoch")  $st";; esac
        printf "  %-22s %s\n" "$name" "$when"
      done
  exit 0
fi

# T0
if [ -n "$AT" ]; then T0="$(date -j -f '%Y-%m-%d %H:%M' "$AT" +%s 2>/dev/null || date -d "$AT" +%s 2>/dev/null)"; else T0="$(date +%s)"; fi
[ -n "$T0" ] || { echo "could not parse --at time: $AT" >&2; exit 2; }

# No runsheet chosen (a single-tier build): borrow the full-day one for its
# trigger/hit rows only. Rows for scenarios not selected are skipped below, so
# a lone tier still gets its timed hits. Its caldera rows are ignored: Caldera
# keeps its rotation, which runs every selected adversary.
RS_BORROWED=0
[ -z "${RUNSHEET:-}" ] && { RUNSHEET=competition-day; RS_BORROWED=1; }
RSFILE=""
[ -n "$RUNSHEET" ] && RSFILE="$REPO/setups/$SETUP/runsheets/$RUNSHEET.tsv"
if [ -z "$RSFILE" ] || [ ! -f "$RSFILE" ]; then
  echo "runsheet not found: $RSFILE; arming nothing. Pick one in the menu or with --value RUNSHEET=<name>." >&2
fi

echo "T0 = $(date -r "$T0" '+%F %T' 2>/dev/null || echo "$T0")   (grace ${GRACE_MIN} min; scenarios: $RANGE_SCENARIOS)"
ensure_clock_server
# T0 itself, for consumers that need the event start (the guards'
# SPREAD=hop-then-chain opens its chain window SPREAD_CHAIN_AT_MIN minutes
# after this clock).
write_clock event-start "$T0"
if [ "$PRACTICE_MIN" -gt 0 ] 2>/dev/null; then
  # the end of the practice, as a persistent unit so a reboot of the box does not lose it
  END_AT=$(( T0 + PRACTICE_MIN * 60 )); [ "$END_AT" -le "$(date +%s)" ] && END_AT=$(( $(date +%s) + 2 ))
  END_WHEN="$(date -u -r "$END_AT" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -d "@$END_AT" '+%Y-%m-%d %H:%M:%S')"
  calin "sudo bash -s" <<REMOTE && echo "  event end: attacks stop and triggers disarm at T+${PRACTICE_MIN} min ($END_WHEN UTC)" || echo "  (could not schedule the event end; run event-start.sh --end by hand)" >&2
cat > /opt/caldera/range-end.sh <<'SCRIPT'
#!/bin/bash
$END_CMD
SCRIPT
chmod 755 /opt/caldera/range-end.sh
cat > /etc/systemd/system/range-end.service <<UNIT
[Unit]
Description=End of the practice: stop red
[Service]
Type=oneshot
ExecStart=/opt/caldera/range-end.sh
UNIT
cat > /etc/systemd/system/range-end.timer <<UNIT
[Unit]
Description=End of the practice
[Timer]
OnCalendar=$END_WHEN UTC
AccuracySec=1s
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && systemctl enable --now range-end.timer >/dev/null 2>&1
REMOTE
fi

# which scenarios' plants.tsv declare which triggers/hits, so we only arm those
# selected and not switched off (PLANTS_OFF)
is_selected_plant() { # ref -> 0 if it belongs to a selected, not-off scenario
  local ref="$1" sc pf
  for sc in $RANGE_SCENARIOS; do
    pf="$REPO/setups/$SETUP/scenarios/$sc/plants.tsv"; [ -f "$pf" ] || continue
    grep -v '^#' "$pf" | awk -F'|' -v r="$ref" '$1==r{found=1} END{exit found?0:1}' || continue
    case " ${PLANTS_OFF:-} " in *" $sc:$ref "*) return 1;; esac
    # the row's `needs` switches (ENABLE_LOCKOUT, ENABLE_DESTRUCTIVE...) must be on, or it stays disarmed
    for need in $(awk -F'|' -v r="$ref" '$1==r{print $6}' "$pf"); do
      [ "$(eval "echo \${$need:-0}")" = 1 ] || return 1
    done
    return 0
  done
  return 1
}

CAL_OPS=0; CAL_DONE=","
if [ -n "$RSFILE" ] && [ -f "$RSFILE" ]; then
  armed=0; skipped=0; pruned=0
  # condensed schedule: scale = FIT_NUM/FIT_DEN, applied to every offset. The
  # span is the last row that will actually run for this selection.
  span=0
  while IFS='|' read -r tmin kind ref note; do
    case "$tmin" in ''|'#'*) continue;; esac
    tmin="$(echo "$tmin" | xargs)"; kind="$(echo "$kind" | xargs)"; ref="$(echo "$ref" | xargs)"
    case "$tmin" in *[!0-9]*) continue;; esac
    case "$kind" in
      trigger|hit) is_selected_plant "$ref" || continue;;
      caldera) [ "$RS_BORROWED" = 1 ] && continue; adv_unselected "$ref" && continue;;
      *) continue;;
    esac
    [ "$tmin" -gt "$span" ] && span="$tmin"
  done < "$RSFILE"
  FIT_NUM=1; FIT_DEN=1
  if [ "$SCHEDULE_FIT" = fit ] && [ "$PRACTICE_MIN" -gt 0 ] 2>/dev/null && [ $(( span * 10 )) -gt $(( PRACTICE_MIN * 9 )) ]; then
    FIT_NUM=$(( PRACTICE_MIN * 9 )); FIT_DEN=$(( span * 10 ))
    echo "condensed: runsheet runs to T+$span, practice is $PRACTICE_MIN min; every offset x $FIT_NUM/$FIT_DEN"
  fi
  caldera_stop_ops   # a rerun replaces the earlier schedule
  while IFS='|' read -r tmin kind ref note; do
    case "$tmin" in ''|'#'*) continue;; esac
    tmin="$(echo "$tmin" | xargs)"; kind="$(echo "$kind" | xargs)"; ref="$(echo "$ref" | xargs)"
    case "$tmin" in *[!0-9]*) echo "  skip row with odd offset: $tmin" >&2; continue;; esac
    # scaled, but never before the grace period ends if the row was written after it
    t=$(( tmin * FIT_NUM / FIT_DEN )); [ "$tmin" -ge "$GRACE_MIN" ] && [ "$t" -lt "$GRACE_MIN" ] && t="$GRACE_MIN"
    case "$kind" in trigger|hit|caldera) ;; *) continue;; esac   # injects are timed by seed-injects.sh, notes by nobody
    [ "$kind" = caldera ] && [ "$RS_BORROWED" = 1 ] && continue
    # past the practice: only rows that would otherwise run are reported as pruned
    if [ "$PRACTICE_MIN" -gt 0 ] 2>/dev/null && [ "$t" -gt "$PRACTICE_MIN" ] 2>/dev/null \
       && { [ "$kind" = caldera ] || is_selected_plant "$ref"; }; then
      # past the practice length: a hit must read disarmed, or a clock file left by an
      # earlier, longer run would still fire it
      case "$kind" in trigger|hit) write_clock "$ref" "$NEVER";; esac
      printf "  pruned  %-22s T+%-4s (%s kind, past the %s min practice length)\n" "$ref" "$t" "$kind" "$PRACTICE_MIN"
      pruned=$((pruned+1))
      continue
    fi
    case "$kind" in
      trigger|hit)
        if [ "${RED_TIMED_HITS:-1}" = 0 ] && is_selected_plant "$ref"; then
          # people play red: nothing fires by itself; they use --fire when they choose
          write_clock "$ref" "$NEVER"; skipped=$((skipped+1))
          printf "  held    %-22s T+%-4s (red fires it: event-start.sh --fire %s)\n" "$ref" "$t" "$ref"
        elif is_selected_plant "$ref"; then
          write_clock "$ref" "$(( T0 + t * 60 ))"; armed=$((armed+1))
          printf "  armed   %-22s T+%-4s (%s)\n" "$ref" "$t" "$(date -r "$(( T0 + t*60 ))" '+%H:%M' 2>/dev/null || echo "")"
        else
          write_clock "$ref" "$NEVER"; skipped=$((skipped+1))
          printf "  disarmed %-21s (not a selected/enabled plant)\n" "$ref"
        fi;;
      caldera)
        [ "$RS_BORROWED" = 1 ] && continue
        [ "${ENABLE_ATTACKS:-1}" = 1 ] && [ "${ENABLE_CALDERA:-1}" = 1 ] || continue
        if adv_unselected "$ref"; then
          printf "  skipped %-22s T+%-4s (caldera: belongs to a scenario not selected)\n" "$ref" "$tmin"
        elif caldera_schedule_op "$ref" "$(( T0 + t * 60 ))" "$tmin"; then
          CAL_OPS=$((CAL_OPS+1)); CAL_DONE="$CAL_DONE$ref,"
          printf "  caldera %-22s T+%-4s (%s)\n" "$ref" "$t" "$(date -r "$(( T0 + t*60 ))" '+%H:%M' 2>/dev/null || echo "")"
        fi;;
    esac
  done < "$RSFILE"
  echo "clock: $armed armed, $skipped disarmed, $pruned pruned; caldera operations scheduled: $CAL_OPS"
fi
# Caldera: the runsheet's own operations replace the rotation; with none, the
# rotation restarts at T0 so its grace period counts from handover.
if [ "$CAL_OPS" -gt 0 ]; then
  # with the rotation stopped, an adversary the runsheet never names would not run at all
  oldIFS=$IFS; IFS=','; for one in ${CALDERA_ADVERSARIES:-}; do one="$(echo "$one" | xargs)"
    case "$CAL_DONE" in *",$one,"*) ;; *) [ -n "$one" ] && echo "  WARN  $one is in the selection but has no caldera row in runsheet '$RUNSHEET', so it will not run";; esac
  done; IFS=$oldIFS
  cal "sudo systemctl stop caldera-attack.timer; true" || true
  echo "  caldera rotation: stopped (the runsheet schedules the operations)"
else
  caldera_rearm_rotation
fi

# re-base inject release times on T0 (idempotent seed skips already-seeded titles;
# run scoring/deploy.sh --reset-db first if you need to re-time an existing board)
T0_ISO="$(date -u -r "$T0" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d "@$T0" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)"
if [ -x scoring/injects/seed-injects.sh ] && [ -n "$T0_ISO" ]; then
  echo "re-basing injects on T0 ($T0_ISO)"
  INJECT_START="$T0_ISO" PRACTICE_MIN="${PRACTICE_MIN:-0}" SCHEDULE_FIT="$SCHEDULE_FIT" scoring/injects/seed-injects.sh 2>&1 | sed 's/^/  /' || echo "  (inject re-base skipped; see scoring/injects/README.md)"
fi
echo "done. Caldera schedule: scripts/caldera-attack.sh status (runsheet operations show as range-op-* timers: systemctl list-timers on the Caldera box)."
