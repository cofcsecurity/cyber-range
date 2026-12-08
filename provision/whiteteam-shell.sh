#!/usr/bin/env bash
# WHITE TEAM coach view (docs/coach-view.md): ordinary logins on this box (the employee accounts included) run inside a labeled tmux session and the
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
Ordinary ssh logins on this box (the employee accounts included) run inside a tmux session labeled "WHITE TEAM". Coaches can watch it, and the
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
# An account created after provisioning has no log yet: ask the root helper (no arguments, it uses the caller's own uid) to make it.
[ -e "$LOG" ] || sudo -n /opt/whiteteam/mklog >/dev/null 2>&1
# The umask is set only inside the pipe-pane command, never for the shell the player gets.
if [ -w "$LOG" ]; then PIPE="umask 077; cat >> '$LOG'"; else PIPE="cat >/dev/null"; fi
# one session per login (never attach to an existing one): a second login as the same account does not land in a live shell
exec tmux -L whiteteam new-session -s "wt-$(id -un)-$$" \; \
  set-option status-left-length 40 \; set-option status-left "[WHITE TEAM] " \; \
  set-option status-right "coaches can watch this session " \; set-option status-style "bg=yellow,fg=black" \; \
  pipe-pane -o "$PIPE"
WRAP
chmod 755 /opt/whiteteam/shell
# mklog: creates the calling account's own log (root-owned directory, file owned by the caller, mode 600). It takes no arguments and
# uses SUDO_UID, so it can only ever create the caller's own file and the directory never has to be writable by anyone else.
cat > /opt/whiteteam/mklog <<'MKLOG'
#!/bin/bash
u="$(getent passwd "${SUDO_UID:-}" | cut -d: -f1)"
[ -n "$u" ] && [ "${SUDO_UID:-0}" -ge 1000 ] || exit 1
f="/var/log/whiteteam/$u.log"
[ -L "$f" ] && exit 1
[ -e "$f" ] || : > "$f"
chown "$u" "$f"; chmod 600 "$f"
MKLOG
chmod 755 /opt/whiteteam/mklog
printf 'ALL ALL=(root) NOPASSWD: /opt/whiteteam/mklog\n' > /etc/sudoers.d/whiteteam-mklog
chmod 440 /etc/sudoers.d/whiteteam-mklog; visudo -cf /etc/sudoers.d/whiteteam-mklog >/dev/null || rm -f /etc/sudoers.d/whiteteam-mklog
# Logs: the directory is root's and can be entered but not listed or written by anyone else. Each wrapped account gets its own
# log, created here, owned by that account, mode 600: a player can append to their own file only and can neither read, replace
# nor pre-create another account's. Root (the capture over SSM) reads and empties them.
install -d -m 711 -o root -g root /var/log/whiteteam
chmod 711 /var/log/whiteteam; chown root:root /var/log/whiteteam
getent passwd | awk -F: '$3 >= 1000 && $7 !~ /nologin|false/ {print $1}' | while read -r u; do
  case "$u" in ubuntu|admin|ec2-user|ssm-user|gold|player|redplayer|blue[0-9]*|t[0-9]*blue[0-9]*|wt-*|nobody) continue;; esac
  f="/var/log/whiteteam/$u.log"; [ -e "$f" ] || : > "$f"; chown "$u" "$f"; chmod 600 "$f"
done
# Appended at the end of the main file (a Match block runs to the end of its file) and between markers so a re-run replaces it.
# The Include lines are left as they are: some boxes deliberately do not load sshd_config.d.
rm -f /etc/ssh/sshd_config.d/20-whiteteam.conf
sed -i '/^# BEGIN WHITE TEAM coach view/,/^# END WHITE TEAM coach view/d' /etc/ssh/sshd_config
cat >> /etc/ssh/sshd_config <<'CONF'

# BEGIN WHITE TEAM coach view (docs/coach-view.md): ordinary logins run in a labeled tmux session
Match User *,!root,!ubuntu,!admin,!ec2-user,!ssm-user,!gold,!player,!redplayer,!blue*,!t*blue*,!wt-coach
    ForceCommand /opt/whiteteam/shell
# END WHITE TEAM coach view
CONF
if sshd -t 2>/dev/null; then systemctl reload ssh 2>/dev/null || systemctl reload sshd; echo "whiteteam-shell: logins wrapped"; else sed -i '/^# BEGIN WHITE TEAM coach view/,/^# END WHITE TEAM coach view/d' /etc/ssh/sshd_config; echo "whiteteam-shell: sshd test failed, left plain"; fi

# ---- interactive coaching (ENABLE_COACH_INTERACTIVE, docs/coach-view.md): a key-only white team login that can attach to a
# player's shared terminal, read-only or read-write, through one root helper that checks its arguments and tells the player.
if [ "${ENABLE_COACH_INTERACTIVE:-0}" = 1 ]; then
  id wt-coach >/dev/null 2>&1 || useradd -m -s /bin/bash -c "WHITE TEAM coach login - OUT OF SCOPE for Red and Blue, do not touch" wt-coach
  passwd -l wt-coach >/dev/null 2>&1 || true
  install -d -m 700 -o wt-coach -g wt-coach /home/wt-coach/.ssh
  cat > /opt/whiteteam/coach-helper <<'HELPER'
#!/bin/bash
# WHITE TEAM: run by the wt-coach login through sudo. list | attach <user> <ro|rw>
# Attaches a coach to the shared tmux session of one ordinary account, and tells that account's terminal.
set -u
cmd="${1:-}"; u="${2:-}"; mode="${3:-ro}"
tm() { runuser -u "$u" -- tmux -L whiteteam "$@"; }
# the account's most recently active wrapped login (sessions are wt-<user>-<pid>); exact names only
latest() { tm list-sessions -F '#{session_activity} #{session_name}' 2>/dev/null | awk -v p="wt-$u-" 'index($2,p)==1{print}' | sort -rn | head -1 | cut -d' ' -f2; }
note() { tm set-option -t "=$S" display-time "$2" >/dev/null 2>&1; tm display-message -t "=$S" "$1" 2>/dev/null; }
[ -n "${TERM:-}" ] && [ "$TERM" != unknown ] && [ "$TERM" != dumb ] || export TERM=xterm-256color
case "$cmd" in
  list)
    for s in /tmp/tmux-*/whiteteam; do
      [ -S "$s" ] || continue
      n=$(getent passwd "${s#/tmp/tmux-}" 2>/dev/null | cut -d: -f1); n=$(stat -c %U "$s")
      [ "$n" = root ] && continue
      runuser -u "$n" -- tmux -L whiteteam list-sessions -F "#{session_name}" 2>/dev/null | grep -q "^wt-$n-" && echo "$n"
    done; exit 0;;
  attach)
    [[ "$u" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] && [ "$u" != root ] && [ "$u" != wt-coach ] || { echo "no such session"; exit 1; }
    # never organizer or staff accounts (gold, the cloud default logins, the jump box logins), whatever session they might have
    case "$u" in gold|ubuntu|admin|ec2-user|ssm-user|player|redplayer|blue[0-9]*|t[0-9]*blue[0-9]*|wt-*) echo "no such session"; exit 1;; esac
    [ "$mode" = rw ] || mode=ro
    S="$(latest)"; [ -n "$S" ] || { echo "$u has no shared terminal session open"; exit 1; }
    logger -t whiteteam "coach attached to $u ($mode) as $(logname 2>/dev/null || echo wt-coach)"
    if [ "$mode" = rw ]; then note "[WHITE TEAM] a coach is in this terminal and can type (live)" 8000
    else note "[WHITE TEAM] a coach is watching this terminal (live, read-only)" 8000; fi
    if [ "$mode" = rw ]; then tm attach-session -t "=$S"; else tm attach-session -r -t "=$S"; fi
    note "[WHITE TEAM] the coach left" 5000
    logger -t whiteteam "coach left $u"; exit 0;;
esac
echo "usage: list | attach <user> <ro|rw>"; exit 2
HELPER
  chmod 755 /opt/whiteteam/coach-helper
  cat > /opt/whiteteam/coach-attach <<'ATTACH'
#!/bin/bash
# WHITE TEAM: the only thing the wt-coach key can run (forced command). "list" or "<user> <ro|rw>".
set -u
read -r a b <<<"${SSH_ORIGINAL_COMMAND:-}"
if [ "$a" = list ]; then exec sudo -n /opt/whiteteam/coach-helper list; fi
exec sudo -n /opt/whiteteam/coach-helper attach "$a" "${b:-ro}"
ATTACH
  chmod 755 /opt/whiteteam/coach-attach
  printf 'wt-coach ALL=(root) NOPASSWD: /opt/whiteteam/coach-helper list, /opt/whiteteam/coach-helper attach *\n' > /etc/sudoers.d/whiteteam
  chmod 440 /etc/sudoers.d/whiteteam; visudo -cf /etc/sudoers.d/whiteteam >/dev/null || rm -f /etc/sudoers.d/whiteteam
  echo "whiteteam-shell: coach attach ready"
fi
