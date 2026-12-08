#!/usr/bin/env bash
# One Kali box for Red (docs/red-kali.md). Run as root on the box by scripts/provision-range.sh, which sends KALI_N, KALI_LOGIN and
# KALI_PASSWORD on stdin first. Kali has no SSM agent by design, so this is reached over ssh like any other box.
#   - one login per box (red<N>) with its own random password: no login or password is valid on two boxes
#   - the image's own `kali` account stops accepting passwords (its key login, the organizers' way in, is untouched)
#   - password logins are allowed for that one login only; the block goes at the END of sshd_config because a Match block runs to
#     the end of the file, so a drop-in (read first) would swallow the rest of the config
# Idempotent: safe to re-run (the password is set again to the value it is given).
set -eu
: "${KALI_N:?}" "${KALI_LOGIN:?}" "${KALI_PASSWORD:?}"
case "$KALI_LOGIN" in red[0-9]*) ;; *) echo "kali-red: login must be red<N>" >&2; exit 1;; esac
id "$KALI_LOGIN" >/dev/null 2>&1 || useradd -m -s /bin/bash "$KALI_LOGIN"
usermod -aG sudo "$KALI_LOGIN" 2>/dev/null || true
printf '%s:%s\n' "$KALI_LOGIN" "$KALI_PASSWORD" | chpasswd
passwd -l kali >/dev/null 2>&1 || true
hostnamectl set-hostname "kali$KALI_N" 2>/dev/null || true
CFG=/etc/ssh/sshd_config
sed -i '/^# range-red-begin$/,/^# range-red-end$/d' "$CFG"
{ printf '\n# range-red-begin\n'; printf 'Match User %s\n    PasswordAuthentication yes\n' "$KALI_LOGIN"; printf '# range-red-end\n'; } >> "$CFG"
grep -q '^PasswordAuthentication' "$CFG" || sed -i '0,/^# range-red-begin$/s//PasswordAuthentication no\n# range-red-begin/' "$CFG"
if sshd -t; then systemctl reload ssh 2>/dev/null || systemctl reload sshd; else echo "kali-red: sshd config test failed, not reloaded" >&2; exit 1; fi
echo "kali$KALI_N: login $KALI_LOGIN set"
