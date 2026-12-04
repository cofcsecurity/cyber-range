#!/usr/bin/env bash
# Security Onion CLIENT setup for the blue Linux boxes. Does nothing unless
# SO_MANAGER_IP is set (Security Onion itself is on-prem and provided to us).
#
#   SO_MODE=syslog  rsyslog forwards auth, syslog and auditd-style logs to the
#                   manager (default; no installer needed; SO must allow syslog
#                   from 10.0.0.0/16, see docs/security-onion.md).
#   SO_MODE=agent   run the Elastic Agent installer served by the SO grid
#                   (SOC > Downloads); give its URL in SO_AGENT_URL.
# Idempotent.
set -euo pipefail
# values passed in the environment win over provision/range.env
_ip="${SO_MANAGER_IP:-}"; _mode="${SO_MODE:-}"; _url="${SO_AGENT_URL:-}"
. /tmp/range.env
SO_MANAGER_IP="${_ip:-${SO_MANAGER_IP:-}}"; SO_MODE="${_mode:-${SO_MODE:-syslog}}"; SO_AGENT_URL="${_url:-${SO_AGENT_URL:-}}"
[ -n "$SO_MANAGER_IP" ] || { echo "so-client: SO_MANAGER_IP not set, skipping"; exit 0; }

if ! timeout 5 bash -c "exec 3<>/dev/tcp/${SO_MANAGER_IP}/443" 2>/dev/null; then
  echo "so-client: WARNING ${SO_MANAGER_IP}:443 unreachable from here (on-prem link / SO firewall?); configuring anyway" >&2
fi

case "${SO_MODE:-syslog}" in
syslog)
  if ! command -v rsyslogd >/dev/null; then
    if command -v apt-get >/dev/null; then
      # AMI package lists can be stale (404 on fetch), so refresh and retry
      export DEBIAN_FRONTEND=noninteractive
      apt-get install -y -qq rsyslog >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq rsyslog >/dev/null; }
    else
      dnf install -y -q rsyslog
    fi
  fi
  PORT="${SO_SYSLOG_PORT:-514}"
  cat > /etc/rsyslog.d/90-securityonion.conf <<CONF
# managed by provision/so-client.sh: forward everything (TCP, queued for link drops)
\$ActionQueueType LinkedList
\$ActionQueueFileName so_fwd
\$ActionResumeRetryCount -1
\$ActionQueueSaveOnShutdown on
*.* @@${SO_MANAGER_IP}:${PORT}
CONF
  systemctl enable rsyslog >/dev/null 2>&1; systemctl restart rsyslog
  logger -t range-so "security onion client test from $(hostname)"
  echo "so-client: rsyslog -> ${SO_MANAGER_IP}:${PORT} ($(systemctl is-active rsyslog))" ;;
agent)
  : "${SO_AGENT_URL:?SO_MODE=agent needs SO_AGENT_URL (Elastic Agent installer from SOC > Downloads)}"
  if [ -d /opt/Elastic/Agent ] || systemctl list-unit-files | grep -q '^elastic-agent'; then
    echo "so-client: elastic-agent already installed ($(systemctl is-active elastic-agent 2>/dev/null || echo unknown))"; exit 0
  fi
  T=$(mktemp -d); cd "$T"
  # SO grids use a self-signed CA, hence -k; the installer then enrolls to the grid's Fleet.
  curl -fsSLk "$SO_AGENT_URL" -o installer && chmod +x installer && ./installer
  echo "so-client: elastic-agent $(systemctl is-active elastic-agent 2>/dev/null || echo installed)" ;;
*) echo "so-client: unknown SO_MODE" >&2; exit 1 ;;
esac
