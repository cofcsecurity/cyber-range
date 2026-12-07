#!/usr/bin/env bash
# Make the blue Linux boxes real services (DNS, MySQL, web, mail, Samba, Mongo).
# The boxes come from AMIs that are bare OS images, so this configures them over
# SSH via the bastion. Idempotent: safe to re-run. Run by range-up.sh after
# `terraform apply`; run by hand any time.
#
#   scripts/provision-range.sh            all boxes
#   scripts/provision-range.sh web mail   just those
#
# Windows boxes (ad, fs, ws1, ws2) are not handled here: their EC2 user data
# sets them up (provision/windows-box.ps1.tftpl).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"
export AWS_PAGER=""
# run by hand: use the saved build choice, so the scenario's web plugins and options stay as built
if [ -z "${RANGE_SCENARIO:-}" ] && [ -f .range-selection.env ]; then set -a; . ./.range-selection.env; set +a; fi
# one scenario or a stacked list are the same thing here: a list of one keeps old builds working
RANGE_SCENARIOS="${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}"
RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
# plant toggles and red-behaviour switches reach each scenario's apply.sh through the environment
export RANGE_SETUP RANGE_SCENARIO RANGE_SCENARIOS PLANTS_OFF
export ENABLE_DESTRUCTIVE ENABLE_LOCKOUT ENABLE_RECOVERY ENABLE_WIN_LIFELINE ENABLE_LATERAL ENABLE_REHITS
export REHIT_MIN RECOVERY_DELAY_MIN RECOVERY_COST RECOVERY_BUDGET HD_AUTO_RECOVERY SPREAD CLOCK_START RUNSHEET PRACTICE_MIN TEMPO_PCT
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
KH="$(mktemp)"; trap 'rm -f "$KH"' EXIT   # rebuilds reuse IPs, so don't trust/keep host keys
# Keepalives: a box that stops answering mid-session (out of memory, say) drops the connection after
# about a minute instead of holding it open for ever. ConnectTimeout also covers the banner exchange.
ALIVE="-o ServerAliveInterval=15 -o ServerAliveCountMax=4"
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 $ALIVE -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 $ALIVE -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -W %h:%p ubuntu@$BASTION"
box() { local ip=$1 user=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }
# direct (not via the bastion) when the target is the bastion itself
boxin() { local ip=$1 user=$2; shift 2; ssh "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }

# web plugins: --web-vulns override from the selection, else the union of every
# selected scenario's default set (de-duplicated, order preserved)
if [ -n "${WEB_VULNS:-}" ]; then WEBV="$WEB_VULNS"; else
  WEBV=""
  for SC in $RANGE_SCENARIOS; do
    f="setups/${RANGE_SETUP:-acme}/scenarios/$SC/scenario.env"; [ -f "$f" ] || continue
    for v in $(. "$f"; echo "${WEB_VULNS:-}" | tr ',' ' '); do
      case ",$WEBV," in *",$v,"*) ;; *) WEBV="${WEBV:+$WEBV,}$v";; esac
    done
  done
fi
[ -z "$WEBV" ] && WEBV=none
# Caldera adversaries: the selection's union (range-select.sh), else the union
# of every selected scenario's own profiles. Passed to the caldera box as
# SCENARIO_ADVERSARIES (range.env is sourced after the environment).
CADV="${CALDERA_ADVERSARIES:-}"
if [ -z "$CADV" ]; then
  for SC in $RANGE_SCENARIOS; do
    f="setups/${RANGE_SETUP:-acme}/scenarios/$SC/scenario.env"; [ -f "$f" ] || continue
    a="$(. "$f"; echo "${CALDERA_ADVERSARIES:-}")"
    oldIFS=$IFS; IFS=','; for one in $a; do one="$(echo "$one" | xargs)"; [ -n "$one" ] && case ",$CADV," in *",$one,"*) ;; *) CADV="${CADV:+$CADV,}$one";; esac; done; IFS=$oldIFS
  done
fi

# order matters: dns first (others re-pick it), mysql before web
PLAN=(
  "dns    10.0.10.5   admin"
  "mysql  10.0.10.20  ec2-user"
  "web    10.0.10.10  ubuntu"
  "mail   10.0.10.40  ubuntu"
  "samba  10.0.10.30  ec2-user"
  "mongo  10.0.10.80  ubuntu"
  "caldera 10.0.30.20 ubuntu"   # red-team automation server (Docker build: several minutes)
  "agents-web  10.0.10.10 ubuntu"   # Caldera foothold agents on the blue Linux boxes
  "agents-mail 10.0.10.40 ubuntu"
  "agents-mongo 10.0.10.80 ubuntu"
  # Security Onion clients (no-op unless SO_MANAGER_IP is set; SO itself is on-prem)
  "so-dns    10.0.10.5   admin"
  "so-mysql  10.0.10.20  ec2-user"
  "so-web    10.0.10.10  ubuntu"
  "so-mail   10.0.10.40  ubuntu"
  "so-samba  10.0.10.30  ec2-user"
  "so-mongo  10.0.10.80  ubuntu"
  # per-box accounts last, so earlier steps can still use the baked-in users
  "users-dns    10.0.10.5   admin"
  "users-web    10.0.10.10  ubuntu"
  "users-mysql  10.0.10.20  ec2-user"
  "users-samba  10.0.10.30  ec2-user"
  "users-mail   10.0.10.40  ubuntu"
  "users-mongo  10.0.10.80  ubuntu"
  "users-bastion $BASTION   ubuntu"
  "vpn    $BASTION    ubuntu"   # WireGuard on the bastion itself (skipped/disabled with ENABLE_VPN=0)
)
WANT=" ${*:-} "; FAIL=0

# One box (one PLAN row). Output goes to stdout, so the caller can run several at once and keep
# each box's lines together.
prov_row() {
  local row="$1" name ip user rc=0 ok
  read -r name ip user <<<"$row"
  echo "[provision] $name ($ip)..."
  ok=0
  for _ in $(seq 1 60); do box "$ip" "$user" true 2>/dev/null && { ok=1; break; }; sleep 5; done
  [ "$ok" = 1 ] || { echo "[provision] $name: unreachable, skipping" >&2; return 1; }
  # SSM lifeline (decision 2026-12-05): idempotent agent check on every Linux box. Amazon Linux and
  # Ubuntu ship it; CentOS and Debian-family images do not, so install AWS's own package for them
  # (https://docs.aws.amazon.com/systems-manager/latest/userguide/manually-install-ssm-agent-linux.html).
  box "$ip" "$user" "R=${AWS_REGION:-us-east-1}; B=https://s3.\$R.amazonaws.com/amazon-ssm-\$R/latest
    if ! command -v amazon-ssm-agent >/dev/null 2>&1 && ! systemctl list-unit-files 2>/dev/null | grep -q ssm-agent; then
      if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
        P=\$(command -v dnf || command -v yum); sudo \$P install -y -q amazon-ssm-agent 2>/dev/null || sudo \$P install -y -q \$B/linux_amd64/amazon-ssm-agent.rpm
      elif command -v dpkg >/dev/null 2>&1; then
        curl -fsSL -o /tmp/ssm.deb \$B/debian_amd64/amazon-ssm-agent.deb && sudo dpkg -i /tmp/ssm.deb; rm -f /tmp/ssm.deb
      fi
    fi
    sudo systemctl enable --now amazon-ssm-agent 2>/dev/null || sudo systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service 2>/dev/null; true" >/dev/null 2>&1 || true
  EXCL="--exclude=./web/vulns"; [ "$name" = web ] && EXCL=""   # scenario sources only go to the web box
  # ship provision/ (range.env + helper files such as the web app) to the box
  COPYFILE_DISABLE=1 tar --no-xattrs -C provision $EXCL --exclude='*.tftpl' --exclude='__pycache__' -cf - . | boxin "$ip" "$user" 'umask 077; rm -rf /tmp/provision && mkdir /tmp/provision && tar -xf - -C /tmp/provision && cp /tmp/provision/range.env /tmp/range.env' >/dev/null
  # the Caldera box also gets the selected scenario's abilities/adversaries
  # (provision/caldera.sh turns them into a bind-mounted stockpile dir)
  if [ "$name" = caldera ]; then
    boxin "$ip" "$user" 'rm -rf /tmp/scenario-caldera && mkdir -p /tmp/scenario-caldera' >/dev/null
    for SC in $RANGE_SCENARIOS; do
      cdir="setups/${RANGE_SETUP:-acme}/scenarios/$SC/caldera"; [ -d "$cdir" ] || continue
      COPYFILE_DISABLE=1 tar --no-xattrs -C "$cdir" -cf - . | boxin "$ip" "$user" 'tar -xf - -C /tmp/scenario-caldera' >/dev/null
    done
  fi
  script="$name"; USERS_BOX=""; USERS_B64=""
  case "$name" in agents-*) script=caldera-agent;; so-*) script=so-client;; users-*) script=users; USERS_BOX="${name#users-}"
    USERS_B64="$(awk -F, -v b="$USERS_BOX" '$1==b' "setups/${RANGE_SETUP:-acme}/users.csv" | base64 | tr -d '\n')";; esac
  # NUM_CLIENTS controls how many WireGuard client configs are generated (consumed by provision/vpn.sh)
  # Default to 10 if not set (backward compatible: same behavior as before)
  NUM_CLIENTS="${NUM_CLIENTS:-10}"
  # settings go in on stdin, not the command line, so they stay out of the box's sudo log
  if { printf 'export %q\n' "NUM_CLIENTS=$NUM_CLIENTS" "VPN_RED_CLIENTS=${VPN_RED_CLIENTS:-3}" "VPN_GOLD_CLIENTS=${VPN_GOLD_CLIENTS:-1}" "ENDPOINT=$BASTION" "ENABLE_VPN=${ENABLE_VPN:-1}" \
         "ENABLE_ATTACKS=${ENABLE_ATTACKS:-1}" "GRACE_MIN=${GRACE_MIN:-}" "PRACTICE_MIN=${PRACTICE_MIN:-0}" "TEMPO_PCT=${TEMPO_PCT:-100}" "RUNSHEET=${RUNSHEET:-}" "USERS_BOX=$USERS_BOX" "USERS_B64=$USERS_B64" \
         "WEB_VULNS=$WEBV" "SCENARIO_ADVERSARIES=$CADV" "SO_MANAGER_IP=${SO_MANAGER_IP:-}" "SO_MODE=${SO_MODE:-}" "SO_AGENT_URL=${SO_AGENT_URL:-}" "SO_SYSLOG_PORT=${SO_SYSLOG_PORT:-514}"
       cat "provision/$script.sh"; } | boxin "$ip" "$user" "sudo bash -s" 2>&1 | grep -v -i "warning\|^$" | tail -2; then :; fi
  [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  box "$ip" "$user" "sudo rm -rf /tmp/provision /tmp/range.env /tmp/scenario-caldera" 2>/dev/null
  return $rc
}

# Which rows run for this selection (the --only list, the option switches)
wanted() { # name ip -> 0 if this row should run
  local name="$1"
  [ "$WANT" = "  " ] || [[ "$WANT" == *" $name "* || "$WANT" == *" ${name%%-*} "* ]] || return 1
  [ "${ENABLE_CALDERA:-1}" = 0 ] && [ "$name" = caldera ] && return 1
  { [ "${ENABLE_BEACONS:-1}" = 0 ] || [ "${ENABLE_CALDERA:-1}" = 0 ]; } && [[ "$name" == agents-* ]] && return 1
  [ "${ENABLE_SO:-}" = 0 ] && [[ "$name" == so-* ]] && return 1
  [ "${SO_CLIENTS:-install}" = manual ] && [[ "$name" == so-* ]] && return 1   # Blue sets the clients up themselves
  if [[ "$name" == so-* && -z "${SO_MANAGER_IP:-}$(grep -E '^SO_MANAGER_IP=.+' provision/range.env 2>/dev/null)" ]]; then return 1; fi
  return 0
}
# Boxes are independent once the DNS box is up, so they are configured in stages and the rows of one
# stage run at the same time (PROVISION_JOBS at once, default 5; 1 = one at a time like before).
# The long pole is the Caldera image build, which now overlaps everything else in its stage.
#   1 dns   2 mysql mail samba mongo caldera   3 web (needs mysql)   4 agents, Security Onion clients   5 accounts   6 VPN
stage_of() {
  case "$1" in dns) echo 1;; mysql|mail|samba|mongo|caldera) echo 2;; web) echo 3;; agents-*|so-*) echo 4;; vpn) echo 6;; *) echo 5;; esac   # vpn and users-bastion share the bastion's package lock
}
JOBS="${PROVISION_JOBS:-5}"; OUT="$(mktemp -d)"; trap 'rm -f "$KH"; rm -rf "$OUT"' EXIT
# Progress marks for scripts/range-status.sh, only when range-up.sh asks (RANGE_PROGRESS_MARKS=1):
# "#progress step=<n>/<total> label=..." before each stage and each scenario hook.
STEP=0; STEPS=0
if [ "${RANGE_PROGRESS_MARKS:-0}" = 1 ]; then
  for stage in 1 2 3 4 5 6; do
    for row in "${PLAN[@]}"; do read -r name ip user <<<"$row"; if [ "$(stage_of "$name")" = "$stage" ] && wanted "$name"; then STEPS=$((STEPS + 1)); break; fi; done
  done
  if [ -z "${*:-}" ]; then for SC in $RANGE_SCENARIOS; do [ -x "setups/${RANGE_SETUP:-acme}/scenarios/$SC/apply.sh" ] && STEPS=$((STEPS + 1)); done; fi
fi
# Time limit per box: a box that is still going after this is stopped (its job and every process it
# started) and counted as failed, so one dead box cannot hold up its stage and the rest of the build.
# Seconds; PROVISION_BOX_TIMEOUT (default 20 min), Caldera PROVISION_CALDERA_TIMEOUT (default 35 min,
# it builds an image).
limit_of() { case "$1" in caldera) echo "${PROVISION_CALDERA_TIMEOUT:-2100}";; *) echo "${PROVISION_BOX_TIMEOUT:-1200}";; esac; }
tree_of() { local p; echo "$1"; for p in $(pgrep -P "$1"); do tree_of "$p"; done; }
kill_tree() { local all; all="$(tree_of "$1")"; kill -TERM $all 2>/dev/null || true; }   # the whole tree at once, so nothing carries on
running() { local c=0 p; for p in "$@"; do kill -0 "$p" 2>/dev/null && c=$((c + 1)); done; echo "$c"; }
FAILED=()
step_mark() { [ "${RANGE_PROGRESS_MARKS:-0}" = 1 ] || return 0; STEP=$((STEP + 1)); echo "#progress step=$STEP/$STEPS label=\"$1\" t=$(date +%s)"; }
for stage in 1 2 3 4 5 6; do
  names=(); rows=()
  for row in "${PLAN[@]}"; do
    read -r name ip user <<<"$row"
    if [ "$(stage_of "$name")" = "$stage" ] && wanted "$name"; then names+=("$name"); rows+=("$row"); fi
  done
  [ ${#names[@]} -gt 0 ] || continue
  step_mark "stage $stage: ${names[*]}"
  i=0; pids=(); dogs=()
  while [ $i -lt ${#names[@]} ]; do
    while [ "$(running ${pids[@]+"${pids[@]}"})" -ge "$JOBS" ]; do sleep 1; done
    n="${names[$i]}"; r="${rows[$i]}"; lim="$(limit_of "$n")"
    ( prov_row "$r" > "$OUT/$n.log" 2>&1; echo $? > "$OUT/$n.rc" ) &
    p=$!; pids+=("$p")
    ( sleep "$lim"; if kill -0 "$p" 2>/dev/null; then echo "$lim" > "$OUT/$n.timeout"; kill_tree "$p"; fi ) &
    dogs+=("$!")
    i=$((i+1))
  done
  for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
  for d in "${dogs[@]}"; do kill_tree "$d"; wait "$d" 2>/dev/null; done
  for n in "${names[@]}"; do
    cat "$OUT/$n.log"
    if [ -f "$OUT/$n.timeout" ]; then
      t="$(cat "$OUT/$n.timeout")"; [ "$t" -ge 60 ] && t="$((t / 60)) min" || t="$t s"
      echo "[provision] $n: timed out after $t and was stopped" >&2
      FAIL=1; FAILED+=("$n (timed out)")
    elif [ "$(cat "$OUT/$n.rc" 2>/dev/null || echo 1)" != 0 ]; then
      FAIL=1; FAILED+=("$n")
    fi
  done
done
# scenario hooks: plant every selected scenario's weaknesses, in order
# (setups/<setup>/scenarios/<name>/apply.sh). Each inherits the red-behaviour
# switches and PLANTS_OFF from the environment exported above.
if [ -z "${*:-}" ]; then
  for SC in $RANGE_SCENARIOS; do
    HOOK="setups/${RANGE_SETUP:-acme}/scenarios/$SC/apply.sh"
    [ -x "$HOOK" ] || continue
    step_mark "scenario $SC"
    echo "[provision] scenario ${SC}..."
    RANGE_SCENARIO="$SC" "$HOOK" || { FAIL=1; FAILED+=("scenario $SC"); }
  done
fi
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "[provision] finished with failures: $(IFS=,; echo "${FAILED[*]}" | sed 's/,/, /g')" >&2
  echo "[provision] re-run just those with: scripts/provision-range.sh <name>..." >&2
else
  echo "[provision] finished: every box is set up"
fi
exit $FAIL
