#!/usr/bin/env bash
# Baseline probe: a read-only "before" snapshot of the live range.
#
# Run it FROM A BOX WITH VPC REACH - the bastion (jumpbox) or the scoring box -
# so it sees the same private network the range does. It records, per blue box:
#   1. whether each service port is open (by IP, TCP connect),
#   2. whether the box's name resolves via the range DNS box (10.0.10.5),
#   3. (optional, best-effort) the box's host firewall posture, via SSH.
#
# It ALWAYS exits 0 - it reports, it does not gate. (Use check-connectivity.sh
# for the pass/fail edge gate.) Keep the generated baseline-<ts>.txt to diff
# against the scoreboard later.
#
# Usage:
#   ./scripts/baseline-probe.sh
#   PROBE_SSH_USERS="blue_dns:ubuntu blue_web:ubuntu blue_CODB:centos" ./scripts/baseline-probe.sh
#
# PROBE_SSH_USERS - space-separated "box:user" pairs. When set, the script SSHes
# into each listed box (range key, port 22) to capture its firewall posture.
# Omit it to skip firewall capture (ports + DNS resolution only). The source
# box must hold the range private key for this to succeed.
#
# The DNS names probed default to each box's short name (blue_dns, blue_web, ...).
# If the range uses FQDNs instead, override them with DNS_NAMES (same order as
# the box list).
set -uo pipefail
export AWS_PAGER=""

RANGE_DNS="${RANGE_DNS:-${BLUE_PREFIX:-10.0.10}.5}"
TS="$(date +%Y%m%d-%H%M%S)"
REPORT="baseline-${TS}.txt"
: > "$REPORT"

log() { echo "$*" | tee -a "$REPORT"; }

# name|ip|os|ports(comma-sep)
BOXES=(
  "blue_dns|${BLUE_PREFIX:-10.0.10}.5|linux|53"
  "blue_web|${BLUE_PREFIX:-10.0.10}.10|linux|80,443,8000"
  "blue_CODB|${BLUE_PREFIX:-10.0.10}.20|linux|3306"
  "blue_centos_samba|${BLUE_PREFIX:-10.0.10}.30|linux|139,445"
  "blue_ubuntu_mail|${BLUE_PREFIX:-10.0.10}.40|linux|25,143,587,993"
  "blue_windows_db|${BLUE_PREFIX:-10.0.10}.50|windows|1433,3389"
  "blue_windows_ad|${BLUE_PREFIX:-10.0.10}.60|windows|53,88,389,636,3268,445,3389"
  "blue_ubuntu|${BLUE_PREFIX:-10.0.10}.80|linux|27017"
  "windows-server-1|${BLUE_PREFIX:-10.0.10}.15|windows|445,3389,5985"
  "windows-server-2|${BLUE_PREFIX:-10.0.10}.25|windows|445,3389,5985"
)

# Optional per-box SSH user map: "box:user box:user ...".
SSH_USERS="${PROBE_SSH_USERS:-}"
ssh_user_for() {
  local box="$1" pair user
  for pair in $SSH_USERS; do
    user="${pair#*:}"
    if [ "${pair%%:*}" = "$box" ]; then echo "$user"; return 0; fi
  done
  return 1
}

# TCP connect test. 0 = open.
port_open() {
  local ip="$1" p="$2"
  if command -v nc >/dev/null 2>&1; then
    nc -z -w 2 "$ip" "$p" >/dev/null 2>&1
    return $?
  fi
  (exec 3<>"/dev/tcp/${ip}/${p}") >/dev/null 2>&1 && { exec 3>&- 3<&-; return 0; }
  return 1
}

# Resolve a name via the range DNS box. Prints resolved IP(s) or "NXDOMAIN/ERR".
resolve_via_range_dns() {
  local name="$1" r
  if command -v dig >/dev/null 2>&1; then
    r="$(dig +short +time=2 +tries=1 @"$RANGE_DNS" "$name" 2>/dev/null \
        | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | tr '\n' ' ')"
    if [ -n "$r" ]; then echo "${r% }"; else echo "NXDOMAIN/ERR"; fi
  elif command -v nslookup >/dev/null 2>&1; then
    r="$(nslookup "$name" "$RANGE_DNS" 2>/dev/null \
        | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | tr '\n' ' ')"
    if [ -n "$r" ]; then echo "${r% }"; else echo "NXDOMAIN/ERR"; fi
  else
    r="$(getent hosts "$name" 2>/dev/null | awk '{print $1}' | head -1)"
    if [ -n "$r" ]; then echo "$r (via system resolver - install dnsutils to query $RANGE_DNS directly)"; else echo "NXDOMAIN/ERR"; fi
  fi
}

# Host firewall posture, best-effort. OS-aware (bash probe for Linux, netsh for
# Windows). Only called when ssh_user_for returns a user for the box.
fw_posture() {
  local box="$1" ip="$2" os="$3" user="$4" out
  local remote
  if [ "$os" = "windows" ]; then
    remote='netsh advfirewall show allprofiles state 2>nul'
  else
    remote='(command -v iptables >/dev/null 2>&1 && { echo "[iptables]"; iptables -S 2>/dev/null | head -40; }); \
            (command -v ufw >/dev/null 2>&1 && { echo "[ufw]"; ufw status verbose 2>/dev/null; }); \
            (command -v firewalld >/dev/null 2>&1 && { echo "[firewalld]"; firewall-cmd --list-all 2>/dev/null | head -40; }); \
            (command -v netsh >/dev/null 2>&1 && { echo "[windows-firewall]"; netsh advfirewall show allprofiles state 2>/dev/null; })'
  fi
  if command -v ssh >/dev/null 2>&1; then
    out="$(timeout 20 ssh -o StrictHostKeyChecking=no -o ConnectTimeout=6 -o BatchMode=yes -p 22 "${user}@${ip}" "$remote" 2>/dev/null)"
    if [ -n "$out" ]; then echo "$out"; else echo "(ssh failed or no firewall tool found on $box)"; fi
  else
    echo "(ssh client unavailable on this box)"
  fi
}

log "=== baseline: $(date) ==="
log "vantage host : $(hostname 2>/dev/null || echo '?')  ($(whoami 2>/dev/null))"
log "range DNS    : $RANGE_DNS"
log ""

for entry in "${BOXES[@]}"; do
  IFS='|' read -r name ip os ports <<<"$entry"
  log "--- $name ($ip) [$os] ---"

  # 1. service ports
  for p in ${ports//,/ }; do
    if port_open "$ip" "$p"; then st="UP  "; else st="DOWN"; fi
    log "    port $st $p"
  done

  # 2. name resolution via the range DNS box
  log "    dns  '$name' via $RANGE_DNS -> $(resolve_via_range_dns "$name")"

  # 3. firewall posture (only if a user was supplied for this box)
  if user="$(ssh_user_for "$name")"; then
    log "    firewall (via ssh ${user}@${ip}):"
    fw_posture "$name" "$ip" "$os" "$user" | sed 's/^/      /' | tee -a "$REPORT"
  else
    log "    firewall: not probed (no user in PROBE_SSH_USERS for $name)"
  fi
  log ""
done

log "=== end baseline ==="
log "Saved to: $(pwd)/$REPORT"
exit 0
