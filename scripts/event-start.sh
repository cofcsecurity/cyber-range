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
#   * re-bases the inject release times on T0 (seed-injects.sh --start).
# It does NOT itself deliver any hit; the implants and Caldera abilities (the
# payload side) read the clock and decide whether their door is still open.
#
#   scripts/event-start.sh                 # T0 = now, from the saved selection's runsheet
#   scripts/event-start.sh --at '2026-03-20 09:00'   # schedule a future T0
#   scripts/event-start.sh --fire leaver-bomb        # set one trigger's clock to now
#   scripts/event-start.sh --disarm leaver-bomb      # set one trigger's clock to never
#   scripts/event-start.sh --show                    # print the clock as wall-clock times
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO"
export AWS_PAGER=""
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
SETUP="${RANGE_SETUP:-acme}"
RANGE_SCENARIOS="${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}"
GRACE_MIN="${GRACE_MIN:-10}"
# Practice length in minutes (written by range-select.sh). 0 = unlimited:
# every runsheet row is armed and every inject seeded. When set, rows past
# T+PRACTICE_MIN are pruned -- a short practice never reaches them -- and
# injects released after it are not seeded (competition-mode plan 5A).
PRACTICE_MIN="${PRACTICE_MIN:-0}"
NEVER=9999999999
CALDERA_IP=10.0.30.20

AT=""; FIRE=""; DISARM=""; SHOW=0
while [ $# -gt 0 ]; do case "$1" in
  --at) AT="$2"; shift;; --fire) FIRE="$2"; shift;; --disarm) DISARM="$2"; shift;;
  --show) SHOW=1;; -h|--help) sed -n 2,20p "$0"; exit 0;;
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
  # read-only static server for the clock dir; idempotent
  calin ubuntu 'sudo install -d -m 755 /opt/caldera/clock && \
    (test -f /etc/systemd/system/range-clock.service || \
     printf "[Unit]\nDescription=Range trigger clock (read-only)\nAfter=network.target\n[Service]\nExecStart=/usr/bin/python3 -m http.server 8899 --directory /opt/caldera/clock --bind '"$CALDERA_IP"'\nRestart=always\n[Install]\nWantedBy=multi-user.target\n" | sudo tee /etc/systemd/system/range-clock.service >/dev/null) && \
    sudo systemctl daemon-reload && sudo systemctl enable --now range-clock.service >/dev/null 2>&1; true'
}
write_clock() { # name epoch
  calin ubuntu "sudo install -d -m 755 /opt/caldera/clock && printf '%s\n' '$2' | sudo tee /opt/caldera/clock/$1 >/dev/null"
}

# single-trigger operations
if [ -n "$FIRE" ];  then ensure_clock_server; write_clock "$FIRE" "$(date +%s)"; echo "armed $FIRE to fire now"; exit 0; fi
if [ -n "$DISARM" ]; then ensure_clock_server; write_clock "$DISARM" "$NEVER"; echo "disarmed $DISARM"; exit 0; fi
if [ "$SHOW" = 1 ]; then
  echo "Clock on $CALDERA_IP:"; cal 'for f in /opt/caldera/clock/*; do [ -f "$f" ] && printf "  %-22s %s\n" "$(basename "$f")" "$(cat "$f")"; done' 2>/dev/null \
    | while read -r name epoch; do
        case "$epoch" in ''|"$NEVER") when="disarmed";; *) when="$(date -r "$epoch" '+%F %T' 2>/dev/null || echo "$epoch")";; esac
        printf "  %-22s %s\n" "$name" "$when"
      done
  exit 0
fi

# T0
if [ -n "$AT" ]; then T0="$(date -j -f '%Y-%m-%d %H:%M' "$AT" +%s 2>/dev/null || date -d "$AT" +%s 2>/dev/null)"; else T0="$(date +%s)"; fi
[ -n "$T0" ] || { echo "could not parse --at time: $AT" >&2; exit 2; }

RUNSHEET="${RUNSHEET:-}"
RSFILE=""
[ -n "$RUNSHEET" ] && RSFILE="$REPO/setups/$SETUP/runsheets/$RUNSHEET.tsv"
if [ -z "$RSFILE" ] || [ ! -f "$RSFILE" ]; then
  echo "no runsheet selected (RUNSHEET=$RUNSHEET); arming nothing. Set one in the preset or with --value RUNSHEET=<name>." >&2
fi

echo "T0 = $(date -r "$T0" '+%F %T' 2>/dev/null || echo "$T0")   (grace ${GRACE_MIN} min; scenarios: $RANGE_SCENARIOS)"
ensure_clock_server
# T0 itself, for consumers that need the event start (the guards'
# SPREAD=hop-then-chain opens its chain window SPREAD_CHAIN_AT_MIN minutes
# after this clock).
write_clock event-start "$T0"

# which scenarios' plants.tsv declare which triggers/hits, so we only arm those
# selected and not switched off (PLANTS_OFF)
is_selected_plant() { # ref -> 0 if it belongs to a selected, not-off scenario
  local ref="$1" sc pf
  for sc in $RANGE_SCENARIOS; do
    pf="$REPO/setups/$SETUP/scenarios/$sc/plants.tsv"; [ -f "$pf" ] || continue
    grep -v '^#' "$pf" | awk -F'|' -v r="$ref" '$1==r{found=1} END{exit found?0:1}' || continue
    case " ${PLANTS_OFF:-} " in *" $sc:$ref "*) return 1;; esac
    return 0
  done
  return 1
}

if [ -n "$RSFILE" ] && [ -f "$RSFILE" ]; then
  armed=0; skipped=0; pruned=0
  while IFS='|' read -r tmin kind ref note; do
    case "$tmin" in ''|'#'*) continue;; esac
    tmin="$(echo "$tmin" | xargs)"; kind="$(echo "$kind" | xargs)"; ref="$(echo "$ref" | xargs)"
    if [ "$PRACTICE_MIN" -gt 0 ] 2>/dev/null && [ "$tmin" -gt "$PRACTICE_MIN" ] 2>/dev/null; then
      printf "  pruned  %-22s T+%-4s (%s kind, past the %s min practice length)\n" "$ref" "$tmin" "$kind" "$PRACTICE_MIN"
      pruned=$((pruned+1))
      continue
    fi
    case "$kind" in trigger|hit) ;; *) continue;; esac
    if is_selected_plant "$ref"; then
      write_clock "$ref" "$(( T0 + tmin * 60 ))"; armed=$((armed+1))
      printf "  armed   %-22s T+%-4s (%s)\n" "$ref" "$tmin" "$(date -r "$(( T0 + tmin*60 ))" '+%H:%M' 2>/dev/null || echo "")"
    else
      write_clock "$ref" "$NEVER"; skipped=$((skipped+1))
      printf "  disarmed %-21s (not a selected/enabled plant)\n" "$ref"
    fi
  done < "$RSFILE"
  echo "clock: $armed armed, $skipped disarmed, $pruned pruned"
fi

# re-base inject release times on T0 (idempotent seed skips already-seeded titles;
# run scoring/deploy.sh --reset-db first if you need to re-time an existing board)
T0_ISO="$(date -u -r "$T0" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d "@$T0" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)"
if [ -x scoring/injects/seed-injects.sh ] && [ -n "$T0_ISO" ]; then
  echo "re-basing injects on T0 ($T0_ISO)"
  INJECT_START="$T0_ISO" PRACTICE_MIN="${PRACTICE_MIN:-0}" scoring/injects/seed-injects.sh 2>&1 | sed 's/^/  /' || echo "  (inject re-base skipped; see scoring/injects/README.md)"
fi
echo "done. Caldera adversary rotation still arms on its own grace timer (scripts/caldera-attack.sh status)."
