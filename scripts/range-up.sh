#!/usr/bin/env zsh
# Build the cyber-range: terraform init -> plan -> apply -auto-approve
set -euo pipefail

# Shortcuts run with a minimal PATH; make sure aws/terraform are found.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# --no-vpn (or ENABLE_VPN=0 in env / scripts/range.env): skip the WireGuard VPN.
# Boxes are then reached over SSH through the bastion (scripts/range-ssh.sh).

# AWS_PROFILE comes from the environment, or from scripts/range.env (untracked,
# local to your machine: `AWS_PROFILE=<your-profile-name>`). See README.md.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/range.env" ] && source "$SCRIPT_DIR/range.env"
# Selection (setup / scenario / on-off options), written by scripts/range-select.sh:
#   --select  pick in a macOS dialog   --pick  pick in the terminal   --last  reuse previous
#   --preset NAME   load presets/NAME.env     --no-vpn / --vpn   quick overrides
# With no selection flags and no saved selection, the defaults are used.
SEL_ARGS=(); PASS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --select) SEL_ARGS+=(--gui);; --pick) SEL_ARGS+=(--tui);; --last) SEL_ARGS+=(--last);;
    --preset) SEL_ARGS+=(--preset "$2"); shift;;
    --no-vpn) PASS+=(--set vpn=off);; --vpn) PASS+=(--set vpn=on);;
  esac; shift
done
if [ ${#SEL_ARGS[@]} -gt 0 ] || [ ${#PASS[@]} -gt 0 ]; then
  case " ${SEL_ARGS[*]} " in *" --gui "*|*" --tui "*) ;; *) PASS+=(--yes);; esac
  "$SCRIPT_DIR/range-select.sh" "${SEL_ARGS[@]}" "${PASS[@]}" || exit 0   # cancelled in the picker: build nothing
fi
[ -f "$SCRIPT_DIR/../.range-selection.env" ] && source "$SCRIPT_DIR/../.range-selection.env"
ENABLE_CALDERA="${ENABLE_CALDERA:-1}"; ENABLE_BEACONS="${ENABLE_BEACONS:-1}"; ENABLE_ATTACKS="${ENABLE_ATTACKS:-1}"; ENABLE_SO="${ENABLE_SO:-0}"
RANGE_SETUP="${RANGE_SETUP:-acme}"; GRACE_MIN="${GRACE_MIN:-10}"; export GRACE_MIN; RANGE_SCENARIO="${RANGE_SCENARIO:-baseline}"; WEB_VULNS="${WEB_VULNS:-}"
# one scenario or a stacked list: a list of one keeps old builds working
RANGE_SCENARIOS="${RANGE_SCENARIOS:-$RANGE_SCENARIO}"; RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
export WEB_VULNS ENABLE_CALDERA ENABLE_BEACONS ENABLE_ATTACKS ENABLE_SO RANGE_SETUP RANGE_SCENARIO RANGE_SCENARIOS
# red-behaviour switches, settings and plant toggles reach provision-range.sh -> each apply.sh
export PLANTS_OFF="${PLANTS_OFF:-}" CALDERA_ADVERSARIES="${CALDERA_ADVERSARIES:-}"
# optional boxes: a box that is not built costs nothing (docs/options.md). The Caldera box also hosts the
# trigger clock, so it stays whenever Caldera or any destructive hit is on.
export ENABLE_SPECTATOR="${ENABLE_SPECTATOR:-1}"
# delays (docs/coach-view.md): ENABLE_SPECTATOR_DELAY off = the public page is live; the length stays SPECTATOR_DELAY_SEC (default 300)
export ENABLE_SPECTATOR_DELAY="${ENABLE_SPECTATOR_DELAY:-1}" ENABLE_COACH="${ENABLE_COACH:-0}" ENABLE_COACH_DELAY="${ENABLE_COACH_DELAY:-1}" ENABLE_COACH_INTERACTIVE="${ENABLE_COACH_INTERACTIVE:-0}"
SPECTATOR_DELAY_SEC="${SPECTATOR_DELAY_SEC:-300}"; COACH_DELAY_SEC="$SPECTATOR_DELAY_SEC"
[ "$ENABLE_SPECTATOR_DELAY" = 0 ] && SPECTATOR_DELAY_SEC=0
[ "$ENABLE_COACH_DELAY" = 0 ] && COACH_DELAY_SEC=0
export SPECTATOR_DELAY_SEC COACH_DELAY_SEC
export ENABLE_KALI="${ENABLE_KALI:-1}" ENABLE_SCORING="${ENABLE_SCORING:-1}" ENABLE_WINDOWS="${ENABLE_WINDOWS:-1}"
export TF_VAR_enable_kali="$([ "$ENABLE_KALI" = 0 ] && echo false || echo true)"
# several Kali boxes for Red (docs/red-kali.md): KALI_COUNT (default 1, the single box; 0 = none), each of KALI_TYPE; the cap is kali-max.env (Terraform refuses more)
export KALI_COUNT="${KALI_COUNT:-1}" KALI_TYPE="${KALI_TYPE:-t2.micro}"
[ "$ENABLE_KALI" = 0 ] && KALI_COUNT=0
export TF_VAR_kali_count="$KALI_COUNT" TF_VAR_kali_instance_type="$KALI_TYPE"
export TF_VAR_enable_scoring="$([ "$ENABLE_SCORING" = 0 ] && echo false || echo true)"
# who may open the spectator overview (port 8090): space-separated CIDRs, default anyone outside the range
[ -n "${SPECTATOR_CIDRS:-}" ] && export TF_VAR_spectator_cidrs="[\"$(echo "$SPECTATOR_CIDRS" | sed 's/  */","/g')\"]"
# Blue teams (docs/multi-team.md): "players:network" per team; empty = one full team, the range as it always was
export BLUE_TEAMS="${BLUE_TEAMS:-}" TF_VAR_blue_teams="${BLUE_TEAMS:-}"
[ -n "$BLUE_TEAMS" ] && python3 "$(cd "$(dirname "$0")/.." && pwd)/scripts/range-teams.py" "$BLUE_TEAMS"
export TF_VAR_enable_windows="$([ "$ENABLE_WINDOWS" = 0 ] && echo false || echo true)"
export TF_VAR_enable_caldera_box="$([ "$ENABLE_CALDERA" = 0 ] && [ "${ENABLE_DESTRUCTIVE:-0}" = 0 ] && echo false || echo true)"
export ENABLE_DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}" ENABLE_LOCKOUT="${ENABLE_LOCKOUT:-0}" ENABLE_RECOVERY="${ENABLE_RECOVERY:-0}"
export ENABLE_WIN_LIFELINE="${ENABLE_WIN_LIFELINE:-0}" ENABLE_LATERAL="${ENABLE_LATERAL:-0}" ENABLE_REHITS="${ENABLE_REHITS:-0}"
export REHIT_MIN="${REHIT_MIN:-30}" RECOVERY_DELAY_MIN="${RECOVERY_DELAY_MIN:-10}" RECOVERY_COST="${RECOVERY_COST:-0}" RECOVERY_BUDGET="${RECOVERY_BUDGET:-0}" HD_AUTO_RECOVERY="${HD_AUTO_RECOVERY:-1}" HD_AUTO_APPLY="${HD_AUTO_APPLY:-1}" HD_AUTO_REPLY="${HD_AUTO_REPLY:-1}"
export SCHEDULE_FIT="${SCHEDULE_FIT:-fit}" SPREAD="${SPREAD:-hop}" CLOCK_START="${CLOCK_START:-manual}" RUNSHEET="${RUNSHEET:-}" PRACTICE_MIN="${PRACTICE_MIN:-0}" TEMPO_PCT="${TEMPO_PCT:-100}"
# The Windows user data embeds each selected scenario's windows/*.ps1 plants (see
# windows-accounts.tf). scenario_name stays for one-tier builds; scenario_names
# is the stacked list the join reads.
export TF_VAR_scenario_name="$RANGE_SCENARIO"
export TF_VAR_scenario_names="$RANGE_SCENARIOS"
# Security Onion (docs/security-onion.md). SO_CLIENTS=manual leaves the clients for Blue to set up.
export SO_MANAGER_IP="${SO_MANAGER_IP:-}" SO_MODE="${SO_MODE:-}" SO_AGENT_URL="${SO_AGENT_URL:-}" SO_SYSLOG_PORT="${SO_SYSLOG_PORT:-514}" SO_CLIENTS="${SO_CLIENTS:-install}"
# Box brokenness (docs/box-brokenness.md): off, light, medium or heavy
export BOX_BROKENNESS="${BOX_BROKENNESS:-off}"
# Spare WireGuard configs per Blue team, made at build and kept back for late arrivals (docs/vpn.md)
export VPN_SPARES="${VPN_SPARES:-2}"
export VPN_RED_CLIENTS VPN_GOLD_CLIENTS VPN_COACH_CLIENTS   # from the selection (sourced above, not exported): provision-range.sh reads them; empty = its defaults
ENABLE_VPN="${ENABLE_VPN:-1}"; export ENABLE_VPN
AWS_PROFILE="${AWS_PROFILE:?Set AWS_PROFILE (env or scripts/range.env) to your AWS CLI profile for the range account (see README.md)}"
export AWS_PROFILE
EXPECTED_ACCOUNT="126301120351"

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

LOG_DIR="$HOME/Library/Logs/cyber-range"
mkdir -p "$LOG_DIR"
# RANGE_BUILD_CHILD=1: this run is the detached build that a terminal run started (below); that run
# already made the log, checked the AWS account and said the build started.
CHILD="${RANGE_BUILD_CHILD:-0}"
if [ "$CHILD" = 1 ]; then LOG_FILE="$RANGE_LOG_FILE"
else LOG_FILE="$LOG_DIR/range-up-$(date +%Y%m%d-%H%M%S).log"; : > "$LOG_FILE"; fi
# Progress marks for scripts/range-status.sh (the terminal and browser progress views):
# one line each, "#progress key=value ... t=<epoch seconds>", in the log only.
mark() { print -r -- "#progress $* t=$(date +%s)" >> "$LOG_FILE"; }
PHASES="terraform provision vpn"
[ "$ENABLE_SCORING" != 0 ] && PHASES="$PHASES scoring"
[ "${CLOCK_START:-manual}" = build ] && PHASES="$PHASES clock"
PHASES="$PHASES summary"
if [ "$CHILD" != 1 ]; then
mark start phases="\"$PHASES\"" scenarios="\"$RANGE_SCENARIOS\""

ACTUAL_ACCOUNT="$(aws sts get-caller-identity --query Account --output text 2>&1)" || {
  osascript -e "display notification \"AWS_PROFILE=$AWS_PROFILE failed to authenticate\" with title \"Cyber Range\" sound name \"Basso\""
  echo "Failed to resolve AWS identity for profile $AWS_PROFILE: $ACTUAL_ACCOUNT" | tee -a "$LOG_FILE"
  mark end=failed reason="\"AWS login failed for profile $AWS_PROFILE\""
  exit 1
}
if [ "$ACTUAL_ACCOUNT" != "$EXPECTED_ACCOUNT" ]; then
  osascript -e "display notification \"Wrong AWS account: got $ACTUAL_ACCOUNT, expected $EXPECTED_ACCOUNT\" with title \"Cyber Range\" sound name \"Basso\""
  echo "Refusing to run: AWS_PROFILE=$AWS_PROFILE resolved to account $ACTUAL_ACCOUNT, expected $EXPECTED_ACCOUNT" | tee -a "$LOG_FILE"
  mark end=failed reason="\"wrong AWS account ($ACTUAL_ACCOUNT)\""
  exit 1
fi

osascript -e "display notification \"Building range under $AWS_PROFILE (account $ACTUAL_ACCOUNT) - this takes a few minutes, watch for the completion notification.\" with title \"Cyber Range\" subtitle \"Build started\""
fi

build_range() {
local STATUS=0 PROV_WARN=0
# the Windows scenario scripts that name the guard's directory are staged per team with that box's own names (docs/organizers/implant-names.md)
python3 scripts/stage-implant.py win-all --teams "$(bash -c '. scripts/lib-teams.sh; team_ids' | tr '\n' ' ')" --scenarios "$RANGE_SCENARIOS" || { echo "staging the Windows plants failed" >&2; exit 1; }
mark phase=terraform
# Every step's exit status counts. (The old block sat on the left of `|| STATUS=$?`, where
# the shell turns `set -e` off, so a failed apply went on to provisioning and "Build complete".)
(
  echo "=== Range build started: $(date) ==="
  echo "AWS profile: $AWS_PROFILE (account $ACTUAL_ACCOUNT)"
  rc=0
  { terraform init -input=false && terraform plan -input=false -out=tfplan && terraform apply -input=false -auto-approve tfplan; } || rc=$?
  rm -f tfplan
  if [ "$rc" -eq 0 ]; then echo "=== Range build finished: $(date) ==="; else echo "=== Terraform FAILED (exit $rc): $(date) ==="; fi
  exit "$rc"
) 2>&1 | tee -a "$LOG_FILE" || STATUS=$?

if [ "$STATUS" -eq 0 ]; then
  # Configure the blue Linux boxes (DNS, MySQL, web, mail, Samba, Mongo) + the VPN.
  # Non-fatal: the range itself is already built.
  mark phase=provision
  if ! RANGE_PROGRESS_MARKS=1 "$REPO_DIR/scripts/provision-range.sh" 2>&1 | tee -a "$LOG_FILE"; then
    PROV_WARN=1
    echo "WARN: provisioning had failures; re-run scripts/provision-range.sh" | tee -a "$LOG_FILE"
  fi
  mark phase=vpn
  "$REPO_DIR/scripts/vpn-configs.sh" 2>&1 | tee -a "$LOG_FILE" || true
  # Bring up the scoring engine (non-fatal: the range itself is already built).
  if [ "$ENABLE_SCORING" = 0 ]; then echo "scoring box not built (ENABLE_SCORING=0): skipping the scoring deploy" | tee -a "$LOG_FILE"
  else
    mark phase=scoring
    if ! "$REPO_DIR/scoring/deploy.sh" 2>&1 | tee -a "$LOG_FILE"; then
      PROV_WARN=1
      echo "WARN: scoring deploy failed; re-run scoring/deploy.sh" | tee -a "$LOG_FILE"
      osascript -e "display notification \"Range built, but scoring deploy failed - see $LOG_FILE\" with title \"Cyber Range\" sound name \"Basso\""
    fi
  fi
  # CLOCK_START=build: T0 is the end of the build. (manual: the organizer runs event-start.sh.)
  if [ "${CLOCK_START:-manual}" = build ]; then
    mark phase=clock
    "$REPO_DIR/scripts/event-start.sh" 2>&1 | tee -a "$LOG_FILE" || echo "WARN: event-start.sh failed; run it by hand" | tee -a "$LOG_FILE"
  fi
  mark phase=summary
  BASTION_IP="$(terraform output -raw bastion_public_ip 2>/dev/null || true)"
  SCORING_IP="$(terraform output -raw scoring_public_ip 2>/dev/null || true)"
  VPN_COUNT="$(find "$REPO_DIR/vpn-configs" -name "*.conf" 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$ENABLE_VPN" = 0 ]; then find "$REPO_DIR/vpn-configs" -name "*.conf" -delete 2>/dev/null || true; VPN_LINE="VPN:                    off (SSH only: scripts/range-ssh.sh <box> [-L local:remote])"
  else VPN_LINE="VPN configs (${VPN_COUNT}):      $REPO_DIR/vpn-configs/  (refreshed this build; one per teammate)"; fi
  CALDERA_LINE="Caldera (red automation): http://10.0.30.20:8888 (VPN, or: scripts/range-ssh.sh caldera -L 8888:localhost:8888); logins: scripts/caldera-attack.sh creds"
  HELP_LINE="Help desk portal:       http://10.0.20.10:8080/ (white subnet; SSH only: scripts/range-ssh.sh scoring -L 8080:localhost:8080). Logins: the helpdesk-blue and helpdesk-gold lines in /opt/scoring/credentials.txt"
  if [ "$ENABLE_VPN" = 0 ]; then MODE="SSH only (no VPN)"; else MODE="with VPN"; fi
  [ "$ENABLE_CALDERA" = 0 ] && CALDERA_LINE="Caldera:                off (not selected)"
  SEL_LINE="Setup / scenarios:     $RANGE_SETUP / $RANGE_SCENARIOS"
  SUMMARY="$(
    echo "=============== Range is up ($MODE) ==============="
    echo "Jumpbox (SSH, ubuntu):  ${BASTION_IP:-unavailable}"
    echo "SSH command:            ssh -i ~/Documents/range.pem ubuntu@${BASTION_IP:-<jumpbox>}"
    echo "Scoreboard:             ${SCORING_IP:+https://$SCORING_IP}  (IP ${SCORING_IP:-unavailable}, self-signed cert)"
    echo "Scoreboard logins:      ssh to the scoring box, cat /opt/scoring/credentials.txt"
    [ "${ENABLE_SPECTATOR:-1}" != 0 ] && echo "Spectator overview:     ${SCORING_IP:+https://$SCORING_IP:8090}  (public, no login, self-signed cert, ${SPECTATOR_DELAY_SEC:-300} s behind the range; closed to Red and Blue inside the range)"
    echo "$SEL_LINE"
    echo "$VPN_LINE"
    echo "$CALDERA_LINE"
    echo "$HELP_LINE"
    [ "${CLOCK_START:-manual}" != build ] && echo "Clock:                  NOT started. Hits stay disarmed and injects keep build-time dates until you run scripts/event-start.sh (T0 = that moment)."
    # Security Onion: say plainly whether the clients were set up or left for Blue
    if [ "${ENABLE_SO:-0}" = 1 ]; then
      if [ "${SO_CLIENTS:-install}" = manual ]; then echo "Security Onion:         ${SO_MANAGER_IP:-?} (clients NOT installed: Blue sets them up, docs/security-onion.md)"
      else echo "Security Onion:         ${SO_MANAGER_IP:-?} (clients installed, mode ${SO_MODE:-syslog})"; fi
    fi
    echo "============================================"
  )"
  echo "$SUMMARY" | tee -a "$LOG_FILE"
  # Passwords: clipboard only, never written to the log file.
  RSSH="$REPO_DIR/scripts/range-ssh.sh"; TMO=""; command -v timeout >/dev/null 2>&1 && TMO="timeout 60"
  SCORE_CREDS="$(${=TMO} "$RSSH" scoring 'sudo cat /opt/scoring/credentials.txt' 2>/dev/null || echo "(unavailable: ssh to the scoring box, cat /opt/scoring/credentials.txt)")"
  CALDERA_CREDS="$(${=TMO} "$RSSH" caldera "sudo grep -E '^(RED|BLUE)_(USER|PASSWORD)=' /opt/caldera/credentials.txt" 2>/dev/null || echo "(unavailable: scripts/caldera-attack.sh creds)")"
  rpw() { grep -E "^$1=" "$REPO_DIR/provision/range.env" | cut -d= -f2; }
  CLIP="$SUMMARY
--- Passwords ---
Scoreboard logins:
$SCORE_CREDS
Caldera (http://10.0.30.20:8888):
$CALDERA_CREDS
Scored service accounts (one password each): range_user $(rpw RANGE_DB_PASSWORD), sambauser $(rpw RANGE_SMB_PASSWORD), mailbox $(rpw RANGE_MAIL_PASSWORD)
Per-box logins: setups/${RANGE_SETUP:-acme}/users.csv"
  SUB="Build complete"; [ "$PROV_WARN" = 1 ] && SUB="Build complete, with warnings (see the log)"
  if [ -n "$BASTION_IP" ]; then
    printf '%s\n' "$CLIP" | pbcopy   # summary + passwords go to the clipboard only
    VPN_NOTE="${VPN_COUNT} VPN configs"; [ "$ENABLE_VPN" = 0 ] && VPN_NOTE="SSH only"
    osascript -e "display notification \"Scoreboard: https://${SCORING_IP:-?} | Details copied to clipboard | ${VPN_NOTE}\" with title \"Cyber Range\" subtitle \"$SUB\" sound name \"Glass\""
  else
    osascript -e "display notification \"Range build complete (jumpbox IP unavailable)\" with title \"Cyber Range\" subtitle \"$SUB\" sound name \"Glass\""
  fi
  # Hand-out folder: Discord message (clipboard), credentials, VPN configs, the Blue team packet; opens it in Finder.
  "$REPO_DIR/scripts/range-handout.sh" 2>&1 | tee -a "$LOG_FILE" | grep -v -i "password" || true
  mark end=ok warnings=$PROV_WARN
else
  osascript -e "display notification \"Range build FAILED - see $LOG_FILE\" with title \"Cyber Range\" sound name \"Basso\""
  mark end=failed reason="\"terraform stopped with an error (exit $STATUS)\""
fi
return "$STATUS"
}

# In a terminal: build in the background and show the progress view (bar, phase, time left).
# Leaving the view (q or Ctrl-C) does not stop the build. RANGE_PROGRESS=0 shows the raw
# output instead, as does a run with no terminal (a Shortcut) or no python3.
# The build runs as its own session (setsid), so closing the terminal window cannot stop it.
# (A trap '' HUP in a subshell is not enough: zsh does not pass the ignore on to the
# subshell's pipelines, and terraform died with the window.)
if [ "$CHILD" = 1 ]; then
  mark pid=$$
  STATUS=0; build_range || STATUS=$?
  exit "$STATUS"
fi
if [ -t 1 ] && [ "${RANGE_PROGRESS:-1}" != 0 ] && command -v python3 >/dev/null 2>&1; then
  RANGE_BUILD_CHILD=1 RANGE_LOG_FILE="$LOG_FILE" ACTUAL_ACCOUNT="$ACTUAL_ACCOUNT" \
    python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' zsh "$0" < /dev/null > /dev/null 2>&1 &
  BUILD_PID=$!
  trap 'true' INT
  W=0; python3 "$SCRIPT_DIR/range-status.py" --watch --log "$LOG_FILE" || W=$?
  trap - INT
  if kill -0 "$BUILD_PID" 2>/dev/null; then
    echo "The build carries on in the background. Check on it: scripts/range-status.sh (or --watch)"
    exit 0
  fi
  exit "$W"
fi
mark pid=$$
STATUS=0; build_range || STATUS=$?
exit "$STATUS"
