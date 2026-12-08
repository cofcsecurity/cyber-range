#!/usr/bin/env bash
# Blue team 2 and up: point this box at its own team's DNS box. The VPC's DHCP option names team 1's DNS (10.0.10.5), and
# a team's subnet cannot reach it, so a box would wait out a timeout on every lookup and never see its team's names.
# TEAM_DNS comes from provision-range.sh. Covers systemd-networkd/resolved (Ubuntu), NetworkManager (CentOS) and
# dhclient (Debian). Safe to run again.
set -uo pipefail
: "${TEAM_DNS:?TEAM_DNS required}"
FALLBACK=10.0.0.2   # the VPC resolver
if systemctl is-active --quiet NetworkManager 2>/dev/null && command -v nmcli >/dev/null; then
  for c in $(nmcli -t -f NAME,TYPE con show --active | awk -F: '$2 ~ /ethernet/ {print $1}'); do
    nmcli con mod "$c" ipv4.dns "$TEAM_DNS $FALLBACK" ipv4.ignore-auto-dns yes 2>/dev/null
    nmcli con up "$c" >/dev/null 2>&1 &
  done; wait
  how=NetworkManager
elif systemctl is-active --quiet systemd-networkd 2>/dev/null; then
  for f in /run/systemd/network/*.network /etc/systemd/network/*.network; do
    [ -f "$f" ] || continue
    mkdir -p "/etc/systemd/network/$(basename "$f").d"
    printf '[Network]\nDNS=%s\nDNS=%s\n\n[DHCPv4]\nUseDNS=no\n' "$TEAM_DNS" "$FALLBACK" > "/etc/systemd/network/$(basename "$f").d/range-team-dns.conf"
  done
  networkctl reload 2>/dev/null; networkctl reconfigure "$(ip -o -4 route show to default | awk '{print $5}' | head -1)" 2>/dev/null
  how=networkd
elif [ -f /etc/dhcp/dhclient.conf ]; then
  sed -i '/range-team-dns/d' /etc/dhcp/dhclient.conf
  printf 'supersede domain-name-servers %s, %s; # range-team-dns\n' "$TEAM_DNS" "$FALLBACK" >> /etc/dhcp/dhclient.conf
  how=dhclient
else
  how=resolv.conf
fi
sleep 2
# whatever the network manager did, the live resolver must now start with the team's box
if ! grep -qE "^nameserver $TEAM_DNS|^DNS=$TEAM_DNS|$TEAM_DNS" /etc/resolv.conf 2>/dev/null && ! resolvectl dns 2>/dev/null | grep -q "$TEAM_DNS"; then
  if [ -L /etc/resolv.conf ] && resolvectl status >/dev/null 2>&1; then resolvectl dns "$(ip -o -4 route show to default | awk '{print $5}' | head -1)" "$TEAM_DNS" "$FALLBACK"
  else chattr -i /etc/resolv.conf 2>/dev/null; printf 'nameserver %s\nnameserver %s\n' "$TEAM_DNS" "$FALLBACK" > /etc/resolv.conf; fi
fi
echo "resolver: $how, team DNS $TEAM_DNS ($(grep -c "$TEAM_DNS" /etc/resolv.conf 2>/dev/null) line(s) in resolv.conf; $(resolvectl dns 2>/dev/null | grep -c "$TEAM_DNS") link(s) in resolved)"
