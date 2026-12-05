#!/usr/bin/env bash
# Per-box accounts for the Linux boxes (and the jump box). Removes the accounts
# baked into the AMIs (the same set, with the same passwords, on every box: see
# range-images scripts/blue_default_users.sh), locks root's baked password, and creates the ones
# listed for this box in setups/acme/users.csv. Rows arrive in USERS_B64
# (base64 of "box,user,password,admin,note" lines for this box).
set -uo pipefail
# `gold` is NOT legacy: it is the out-of-band management/recovery account (the
# same name on every box, out of competition scope). Keep the AMI's baked gold
# account - it carries the organizer key - and make sure it exists, is in sudo,
# and has NOPASSWD so recover.py can chpasswd non-interactively.
LEGACY="alovelace aturing sysproc fbrooks rrivest ghopper ltorvalds irhodes gold-team black-team"
for u in $LEGACY; do
  id "$u" >/dev/null 2>&1 && { pkill -KILL -u "$u" 2>/dev/null; userdel -rf "$u" 2>/dev/null; echo "users: removed $u"; }
done
# root shares one baked password across the images; no login may work on two boxes
passwd -l root >/dev/null 2>&1 && echo "users: root password locked"
ADMINGRP=sudo; getent group sudo >/dev/null || ADMINGRP=wheel
id gold >/dev/null 2>&1 || { useradd -m -s /bin/bash gold; echo "users: created gold"; }
usermod -aG "$ADMINGRP" gold
echo 'gold ALL=(root) NOPASSWD: ALL' > /etc/sudoers.d/gold
chmod 440 /etc/sudoers.d/gold && visudo -cf /etc/sudoers.d/gold >/dev/null
echo "${USERS_B64:-}" | base64 -d 2>/dev/null | while IFS=, read -r box user pass admin note; do
  [ -z "${user:-}" ] && continue
  id "$user" >/dev/null 2>&1 || useradd -m -s /bin/bash "$user"
  echo "$user:$pass" | chpasswd
  [ "$admin" = yes ] && usermod -aG "$ADMINGRP" "$user"
  echo "users: $user ($([ "$admin" = yes ] && echo admin || echo standard))"
done
if [ "${USERS_BOX:-}" = bastion ]; then
  command -v nmap >/dev/null || { apt-get update -qq; apt-get install -y -qq nmap; }
  rm -f /etc/ssh/sshd_config.d/10-player.conf
  # a Match block must come last in the main file to apply to the rest correctly
  grep -q '^Match User player' /etc/ssh/sshd_config || cat >> /etc/ssh/sshd_config <<'SSHD'

Match User player
    PasswordAuthentication yes
    AllowTcpForwarding local
    GatewayPorts no
    PermitTunnel no
    X11Forwarding no
    AllowAgentForwarding no
SSHD
  # the organizer account's files (VPN configs, keys) stay out of the player's reach
  chmod 700 /home/ubuntu 2>/dev/null || true
  if sshd -t; then systemctl reload ssh 2>/dev/null || systemctl reload sshd; else echo "users: sshd config test failed, not reloaded" >&2; fi
  echo "users: player login enabled, nmap $(command -v nmap)"
fi
