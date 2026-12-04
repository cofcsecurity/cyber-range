#!/usr/bin/env bash
# Is the on-prem Security Onion grid reachable from the range, and are the
# clients shipping? Read-only. Run from your laptop (uses range-ssh.sh).
#   SO_MANAGER_IP=192.168.50.10 scripts/check-so.sh
set -uo pipefail
: "${SO_MANAGER_IP:?set SO_MANAGER_IP}"
S="$(cd "$(dirname "$0")" && pwd)/range-ssh.sh"
fail=0
probe() { # box port label
  if "$S" "$1" "timeout 5 bash -c 'exec 3<>/dev/tcp/${SO_MANAGER_IP}/$2'" 2>/dev/null; then echo "ok    $1 -> SO:$2 ($3)"
  else echo "FAIL  $1 -> SO:$2 ($3)"; fail=1; fi
}
for b in bastion web mail mongo dns mysql samba; do
  probe $b 443 "SOC/downloads"; probe $b 8220 "fleet enroll"; probe $b 5055 "logstash (agents)"
done
[ "${SO_MODE:-syslog}" = syslog ] && for b in web mail mongo; do probe $b "${SO_SYSLOG_PORT:-514}" syslog; done
echo "--- client services"
for b in web mail mongo dns mysql samba; do
  echo -n "$b: "; "$S" $b 'systemctl is-active elastic-agent rsyslog 2>/dev/null | tr "\n" " "; echo' 2>/dev/null || echo unreachable
done
exit $fail
