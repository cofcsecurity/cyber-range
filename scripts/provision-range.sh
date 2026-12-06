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
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -W %h:%p ubuntu@$BASTION"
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
for row in "${PLAN[@]}"; do
  read -r name ip user <<<"$row"
  [ "$WANT" = "  " ] || [[ "$WANT" == *" $name "* || "$WANT" == *" ${name%%-*} "* ]] || continue
  [ "${ENABLE_CALDERA:-1}" = 0 ] && [ "$name" = caldera ] && continue
  { [ "${ENABLE_BEACONS:-1}" = 0 ] || [ "${ENABLE_CALDERA:-1}" = 0 ]; } && [[ "$name" == agents-* ]] && continue
  [ "${ENABLE_SO:-}" = 0 ] && [[ "$name" == so-* ]] && continue
  [ "${SO_CLIENTS:-install}" = manual ] && [[ "$name" == so-* ]] && continue   # Blue sets the clients up themselves
  if [[ "$name" == so-* && -z "${SO_MANAGER_IP:-}$(grep -E '^SO_MANAGER_IP=.+' provision/range.env 2>/dev/null)" ]]; then continue; fi
  echo "[provision] $name ($ip)..."
  ok=0
  for _ in $(seq 1 24); do box "$ip" "$user" true 2>/dev/null && { ok=1; break; }; sleep 5; done
  [ "$ok" = 1 ] || { echo "[provision] $name: unreachable, skipping" >&2; FAIL=1; continue; }
  # SSM lifeline (decision 2026-12-05): idempotent agent check on every Linux
  # box. AL2023 ships amazon-ssm-agent; enable it, install only if missing.
  box "$ip" "$user" 'command -v amazon-ssm-agent >/dev/null 2>&1 || sudo dnf install -y -q amazon-ssm-agent 2>/dev/null || sudo yum install -y -q amazon-ssm-agent; sudo systemctl enable --now amazon-ssm-agent 2>/dev/null; true' >/dev/null 2>&1 || true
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
  if { printf 'export %q\n' "NUM_CLIENTS=$NUM_CLIENTS" "ENDPOINT=$BASTION" "ENABLE_VPN=${ENABLE_VPN:-1}" \
         "ENABLE_ATTACKS=${ENABLE_ATTACKS:-1}" "GRACE_MIN=${GRACE_MIN:-}" "PRACTICE_MIN=${PRACTICE_MIN:-0}" "TEMPO_PCT=${TEMPO_PCT:-100}" "RUNSHEET=${RUNSHEET:-}" "USERS_BOX=$USERS_BOX" "USERS_B64=$USERS_B64" \
         "WEB_VULNS=$WEBV" "SCENARIO_ADVERSARIES=$CADV" "SO_MANAGER_IP=${SO_MANAGER_IP:-}" "SO_MODE=${SO_MODE:-}" "SO_AGENT_URL=${SO_AGENT_URL:-}" "SO_SYSLOG_PORT=${SO_SYSLOG_PORT:-514}"
       cat "provision/$script.sh"; } | boxin "$ip" "$user" "sudo bash -s" 2>&1 | grep -v -i "warning\|^$" | tail -2; then :; fi
  [ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1
  box "$ip" "$user" "sudo rm -rf /tmp/provision /tmp/range.env /tmp/scenario-caldera" 2>/dev/null
done
# scenario hooks: plant every selected scenario's weaknesses, in order
# (setups/<setup>/scenarios/<name>/apply.sh). Each inherits the red-behaviour
# switches and PLANTS_OFF from the environment exported above.
if [ -z "${*:-}" ]; then
  for SC in $RANGE_SCENARIOS; do
    HOOK="setups/${RANGE_SETUP:-acme}/scenarios/$SC/apply.sh"
    [ -x "$HOOK" ] || continue
    echo "[provision] scenario ${SC}..."
    RANGE_SCENARIO="$SC" "$HOOK" || FAIL=1
  done
fi
exit $FAIL
