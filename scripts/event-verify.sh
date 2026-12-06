#!/usr/bin/env bash
# event-verify.sh - pre-handover check for a stacked (competition-mode) build.
# Runs every selected scenario's verify.sh, then the stack-level checks that a
# single scenario can't see: duplicate Caldera ids across scenarios, Windows
# user-data size, and (before event-start.sh) that every trigger reads disarmed.
# Read-only. Run it after the build, before event-start.sh.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO"
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
SETUP="${RANGE_SETUP:-acme}"
RANGE_SCENARIOS="${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}"
NEVER=9999999999; CALDERA_IP=10.0.30.20; FAIL=0

echo "=== scenario verifies: $RANGE_SCENARIOS ==="
for sc in $RANGE_SCENARIOS; do
  v="setups/$SETUP/scenarios/$sc/verify.sh"
  if [ -x "$v" ]; then echo "--- $sc ---"; "$v" || FAIL=1; else echo "--- $sc (no verify.sh) ---"; fi
done

echo "=== stack checks ==="

# 1. duplicate Caldera ability / adversary ids across the selected scenarios
dupe="$(for sc in $RANGE_SCENARIOS; do
          d="setups/$SETUP/scenarios/$sc/caldera"; [ -d "$d" ] || continue
          grep -rhoE '^\s*(id|adversary_id):\s*\S+' "$d" 2>/dev/null | awk '{print $2}'
        done | sort | uniq -d)"
if [ -n "$dupe" ]; then echo "  FAIL duplicate Caldera id(s) across scenarios:"; echo "$dupe" | sed 's/^/        /'; FAIL=1
else echo "  ok   no duplicate Caldera ids"; fi

# 2. Windows user-data source size per box (warn near the 16 KB limit; S3 fallback not built)
for box in dc fs ws1 ws2; do
  bytes=0
  for sc in $RANGE_SCENARIOS; do
    f="setups/$SETUP/scenarios/$sc/windows/$box.ps1"; [ -f "$f" ] || continue
    bytes=$(( bytes + $(wc -c < "$f") ))
  done
  if [ "$bytes" -gt 15000 ]; then echo "  FAIL $box Windows plants total ${bytes}B (>15 KB; needs the S3 fallback)"; FAIL=1
  elif [ "$bytes" -gt 0 ]; then echo "  ok   $box Windows plants ${bytes}B"; fi
done

# 3. SSM lifeline: every running box must be a healthy SSM instance
#    (decision 2026-12-05 - SSM is the lifeline on all 14 boxes)
export AWS_PAGER=""
ssm="$(aws ssm describe-instance-information \
        --query 'InstanceInformationList[].[InstanceId,PingStatus]' --output text 2>/dev/null)"
boxes="$(aws ec2 describe-instances \
          --query 'Reservations[].Instances[].[InstanceId,Tags[?Key==`Name`]|[0].Value,State.Name]' \
          --output text 2>/dev/null)"
if [ -z "$boxes" ]; then
  echo "  --   SSM audit skipped (no running instances / AWS unreachable)"
else
  unhealthy=""
  while IFS=$'\t' read -r id name state; do
    [ "$state" = running ] || continue
    case "$name" in Kali*) continue;; esac   # Red's attack box: Gold never recovers it, no SSM agent by design
    st="$(printf '%s\n' "$ssm" | awk -v i="$id" '$1==i {print $2}')"
    case "$st" in Online|Ping|Active) ;; *) unhealthy="$unhealthy ${name:-$id}(${st:-missing})" ;; esac
  done <<<"$boxes"
  stopped="$(aws ec2 describe-instances --filters Name=tag:Project,Values=cyber-range Name=instance-state-name,Values=stopped,stopping \
              --query 'Reservations[].Instances[].Tags[?Key==`Name`]|[].Value' --output text 2>/dev/null | tr '\t' ',')"
  if [ -n "$stopped" ]; then
    echo "  FAIL range boxes are stopped: $stopped   (scripts/range-pause.sh start)"
    FAIL=1
  fi
  if [ -n "$unhealthy" ]; then
    echo "  FAIL boxes not healthy SSM instances:$unhealthy"
    echo "        (check the amazon-ssm-agent service and the IMDS route on each)"
    FAIL=1
  else
    echo "  ok   every running box is a healthy SSM instance"
  fi
fi

# 4. triggers disarmed (only meaningful before event-start.sh; skipped if the
#    clock server isn't up yet)
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
if [ -f "$KEY" ] && [ -n "$BASTION" ]; then
  KH="$(mktemp)"; MUXD="$(mktemp -d)"; trap 'rm -rf "$KH" "$MUXD"' EXIT
  OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
  PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
  clock="$(ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$CALDERA_IP" 'for f in /opt/caldera/clock/*; do [ -f "$f" ] && printf "%s %s\n" "$(basename "$f")" "$(cat "$f")"; done' 2>/dev/null || true)"
  if [ -z "$clock" ]; then echo "  ok   no clock files yet (triggers disarmed until event-start.sh)"
  else
    armed="$(echo "$clock" | awk -v n="$NEVER" '$2!=n && $2!="" {print $1}')"
    if [ -n "$armed" ]; then echo "  WARN some triggers already armed (run before event-start, or after a reset):"; echo "$armed" | sed 's/^/        /'
    else echo "  ok   every clock file reads disarmed"; fi
  fi
else
  echo "  --   trigger audit skipped (no SSH key or bastion IP)"
fi

echo "==="
[ "$FAIL" = 0 ] && echo "event-verify: PASS" || echo "event-verify: FAIL"
exit $FAIL
