#!/usr/bin/env bash
# WHITE TEAM coach view (docs/coach-view.md): staff logins on this box run inside a labeled tmux session and the
# session's output is copied to a log the scoring box collects (over AWS SSM) for the coaches' delayed view.
# Only ssh logins of ordinary accounts: root, the organizer logins (ubuntu, admin, ec2-user), services, scoring and
# Red's tooling are not wrapped. Players can see it (the status line says so) and, being root, could remove it.
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive
command -v tmux >/dev/null 2>&1 || { apt-get install -y -qq tmux >/dev/null 2>&1 || dnf install -y -q tmux >/dev/null 2>&1 || yum install -y -q tmux >/dev/null 2>&1; }
command -v tmux >/dev/null 2>&1 || { echo "whiteteam-shell: tmux unavailable, logins stay plain"; exit 0; }

install -d -m 755 /opt/whiteteam
cat > /opt/whiteteam/README-OUT-OF-SCOPE.txt <<'NOTE'
WHITE TEAM infrastructure, OUT OF SCOPE for Red and Blue: not malware, do not attack it.
Staff ssh logins on this box run inside a tmux session labeled "WHITE TEAM". Coaches can watch it, and the
session's output is copied to /var/log/whiteteam for the coaches' delayed view. Nothing is changed on the box by it.
Details: docs/coach-view.md
NOTE
cat > /opt/whiteteam/shell <<'WRAP'
#!/bin/bash
# WHITE TEAM: the login shell wrapper (docs/coach-view.md). Commands and file transfers pass straight through.
if [ -n "${SSH_ORIGINAL_COMMAND:-}" ]; then
  case "$SSH_ORIGINAL_COMMAND" in
    internal-sftp*|*sftp-server*) for p in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server; do [ -x $p ] && exec $p; done;;
  esac
  exec "${SHELL:-/bin/bash}" -c "$SSH_ORIGINAL_COMMAND"
fi
[ -n "${TMUX:-}" ] && exec "${SHELL:-/bin/bash}" -l
LOG="/var/log/whiteteam/$(id -un).log"
exec tmux -L whiteteam new-session -A -s "wt-$(id -un)" \; \
  set-option status-left-length 40 \; set-option status-left "[WHITE TEAM] " \; \
  set-option status-right "coaches can watch this session " \; set-option status-style "bg=yellow,fg=black" \; \
  pipe-pane -o "cat >> $LOG"
WRAP
chmod 755 /opt/whiteteam/shell
install -d -m 1733 /var/log/whiteteam
# Appended at the end of the main file (a Match block runs to the end of its file) and between markers so a re-run replaces it.
# The Include lines are left as they are: some boxes deliberately do not load sshd_config.d.
rm -f /etc/ssh/sshd_config.d/20-whiteteam.conf
sed -i '/^# BEGIN WHITE TEAM coach view/,/^# END WHITE TEAM coach view/d' /etc/ssh/sshd_config
cat >> /etc/ssh/sshd_config <<'CONF'

# BEGIN WHITE TEAM coach view (docs/coach-view.md): staff logins run in a labeled tmux session
Match User *,!root,!ubuntu,!admin,!ec2-user,!ssm-user,!player,!redplayer
    ForceCommand /opt/whiteteam/shell
# END WHITE TEAM coach view
CONF
if sshd -t 2>/dev/null; then systemctl reload ssh 2>/dev/null || systemctl reload sshd; echo "whiteteam-shell: logins wrapped"; else sed -i '/^# BEGIN WHITE TEAM coach view/,/^# END WHITE TEAM coach view/d' /etc/ssh/sshd_config; echo "whiteteam-shell: sshd test failed, left plain"; fi
