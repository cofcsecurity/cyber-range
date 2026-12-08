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
# gold logs in with the organizer key only: the image bakes the same gold password into every box,
# and no login may work on two boxes. sudo is NOPASSWD, so nothing needs the password.
passwd -l gold >/dev/null 2>&1 && echo "users: gold password locked (key only)"
echo 'gold ALL=(root) NOPASSWD: ALL' > /etc/sudoers.d/gold
chmod 440 /etc/sudoers.d/gold && visudo -cf /etc/sudoers.d/gold >/dev/null
# This image's sshd_config has no Include line, so drop-ins in sshd_config.d are never read
# and the lockout (50-range-lockout.conf) would do nothing. Include that one file only:
# a blanket Include would also load 60-cloudimg-settings.conf (PasswordAuthentication no)
# ahead of the main file and shut players out of password logins.
if [ -f /etc/ssh/sshd_config ] && ! grep -qi '^Include.*50-range-lockout' /etc/ssh/sshd_config; then
  sed -i '1i Include /etc/ssh/sshd_config.d/50-range-lockout.conf' /etc/ssh/sshd_config
  sshd -t && { systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null; echo "users: sshd reads the lockout drop-in"; } \
    || { sed -i '1d' /etc/ssh/sshd_config; echo "users: sshd rejected the Include; reverted" >&2; }
fi
# The organizer key must be on gold for recover.py's SSH path. The image does not always
# carry it, so copy the EC2 key pair's public key from the default login user when missing.
if [ ! -s /home/gold/.ssh/authorized_keys ]; then
  for src in /home/ubuntu/.ssh/authorized_keys /home/ec2-user/.ssh/authorized_keys; do
    [ -s "$src" ] || continue
    install -d -m 700 -o gold -g gold /home/gold/.ssh
    install -m 600 -o gold -g gold "$src" /home/gold/.ssh/authorized_keys
    echo "users: gold got the organizer key"; break
  done
fi
echo "${USERS_B64:-}" | base64 -d 2>/dev/null | while IFS=, read -r box user pass admin note; do
  [ -z "${user:-}" ] && continue
  id "$user" >/dev/null 2>&1 || useradd -m -s /bin/bash "$user"
  echo "$user:$pass" | chpasswd
  # the coach view's per-account log (provision/whiteteam-shell.sh), if it is already set up: root's directory, the account's own file
  if [ -d /var/log/whiteteam ]; then f="/var/log/whiteteam/$user.log"; [ -e "$f" ] || : > "$f"; chown "$user" "$f"; chmod 600 "$f"; fi
  [ "$admin" = yes ] && usermod -aG "$ADMINGRP" "$user"
  echo "users: $user ($([ "$admin" = yes ] && echo admin || echo standard))"
done
if [ "${USERS_BOX:-}" = bastion ]; then
  rm -f /etc/ssh/sshd_config.d/10-player.conf
  # Tunnels (ssh -L) are held to the role's part of the range with PermitOpen, the same split as the VPN (provision/vpn.sh):
  # the Blue logins are one per player, `blue<i>` on team 1 and `t<k>blue<i>` on team k (the VPN config names), and `redplayer` is Red.
  # TEAM_ID / TEAM_PREFIX / PLAYER_USERS / ALL_BLUE_PREFIXES come from provision-range.sh: team 1 is 10.0.10, team k its own subnet.
  # Each login has its own Match block, replaced on its own so a later team's run keeps the others. Every player on a team gets the same
  # PermitOpen (the team's boxes and the help desk), and a login that is not on this team's list is never touched.
  TEAM_ID="${TEAM_ID:-1}"; TEAM_PREFIX="${TEAM_PREFIX:-10.0.10}"; ALL_BLUE_PREFIXES="${ALL_BLUE_PREFIXES:-10.0.10}"
  # (with no list passed, every Blue login among this box's rows)
  [ -n "${PLAYER_USERS:-}" ] || PLAYER_USERS="$(echo "${USERS_B64:-}" | base64 -d 2>/dev/null | awk -F, '$2 ~ /^(t[0-9]+)?blue[0-9]+$/ {printf "%s ", $2}')"
  ips_of() { local out="" p o; for p in "$@"; do for o in 5 10 15 20 25 30 40 50 60 80; do out="$out $p.$o:*"; done; done; echo "${out# }"; }
  BLUE_IPS="$(ips_of "$TEAM_PREFIX")"; ALL_BLUE_IPS="$(ips_of $ALL_BLUE_PREFIXES)"
  drop_match() { sed -i "/^Match User $1\$/,/^\$/d" /etc/ssh/sshd_config; }
  # older builds: the shared `player` / `player<k>` login's block, and redplayer's written without a blank line at the end
  drop_match player
  [ "$TEAM_ID" = 1 ] && drop_match redplayer
  for u in $PLAYER_USERS; do drop_match "$u"; done
  # the Blue and redplayer blocks must be the last in the file: Match runs to the end of the file
  for u in $PLAYER_USERS; do
    cat >> /etc/ssh/sshd_config <<SSHD

Match User $u
    PasswordAuthentication yes
    AllowTcpForwarding local
    PermitOpen $BLUE_IPS 10.0.20.10:80 10.0.20.10:443 10.0.20.10:8080
    GatewayPorts no
    PermitTunnel no
    X11Forwarding no
    AllowAgentForwarding no

SSHD
  done
  if [ "$TEAM_ID" = 1 ]; then
    # every Kali box (KALI_COUNT, docs/red-kali.md): 10.0.30.10 and up; with one box this is the old single entry
    KALI_PERMIT=""; for n in $(awk -v n="${KALI_COUNT:-1}" 'BEGIN{for(i=1;i<=n;i++)print i}'); do KALI_PERMIT="${KALI_PERMIT:+$KALI_PERMIT }10.0.30.$((9 + n)):*"; done
    cat >> /etc/ssh/sshd_config <<SSHD

Match User redplayer
    PasswordAuthentication yes
    AllowTcpForwarding local
    PermitOpen $ALL_BLUE_IPS $KALI_PERMIT 10.0.30.20:* 10.0.20.10:80 10.0.20.10:443
    GatewayPorts no
    PermitTunnel no
    X11Forwarding no
    AllowAgentForwarding no

SSHD
  fi
  # the organizer account's files (VPN configs, keys) stay out of the player's reach
  chmod 700 /home/ubuntu 2>/dev/null || true
  if sshd -t; then systemctl reload ssh 2>/dev/null || systemctl reload sshd; else echo "users: sshd config test failed, not reloaded" >&2; fi
  # The player logins have a shell here, and this subnet can reach every Blue team: hold each login to its own part of the range
  # (provision/player-jail.sh), and keep the logins' homes private from each other.
  install -m 755 /tmp/provision/player-jail.sh /usr/local/sbin/range-player-jail
  for u in $PLAYER_USERS; do /usr/local/sbin/range-player-jail add "$u" "${TEAM_PREFIX}.0/24" 80,443,8080; done
  if [ "$TEAM_ID" = 1 ]; then
    RED_NETS="10.0.30.0/24"; for p in $ALL_BLUE_PREFIXES; do RED_NETS="$RED_NETS,$p.0/24"; done
    /usr/local/sbin/range-player-jail add redplayer "$RED_NETS" 80,443
  fi
  cat > /etc/systemd/system/range-player-jail.service <<'UNIT'
[Unit]
Description=Range jump box: hold each player login to its own part of the range
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/range-player-jail apply

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload; systemctl enable range-player-jail >/dev/null 2>&1
  for u in $PLAYER_USERS redplayer; do [ -d "/home/$u" ] && chmod 750 "/home/$u"; id "$u" >/dev/null 2>&1 && gpasswd -d "$u" sudo >/dev/null 2>&1; done
  echo "users: player logins held to their own networks"
  echo "users: player login enabled"
fi
