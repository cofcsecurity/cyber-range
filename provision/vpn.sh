#!/usr/bin/env bash
# Bastion (Ubuntu): WireGuard VPN so team laptops reach the whole range
# (10.0.0.0/16: blue boxes, Kali, scoring) directly, no per-service tunnels.
# Laptop traffic is NAT-ed (masqueraded) behind the bastion, so no VPC route or
# source/dest-check changes are needed. UDP 51820 is already open via the
# default SG. Needs ENDPOINT (bastion public IP) from the caller.
#
# Creates NUM_CLIENTS client configs in /etc/wireguard/clients/ (fetch with
# scripts/vpn-configs.sh). Idempotent: keys/configs are created once.
set -euo pipefail
. /tmp/range.env
# ENABLE_VPN=0: the VPN is optional. Turn it off (and keep it off) so a quick
# practice session uses SSH through the bastion only (scripts/range-ssh.sh).
if [ "${ENABLE_VPN:-1}" = 0 ]; then
  systemctl disable --now wg-quick@wg0 >/dev/null 2>&1 || true
  echo "vpn: disabled (ENABLE_VPN=0); reach boxes with scripts/range-ssh.sh"
  exit 0
fi
: "${ENDPOINT:?ENDPOINT (bastion public IP) required}"
NUM_CLIENTS="${NUM_CLIENTS:-10}"
export DEBIAN_FRONTEND=noninteractive
dpkg -s wireguard >/dev/null 2>&1 || { apt-get update -qq; apt-get install -y -qq wireguard; }

umask 077
mkdir -p /etc/wireguard/clients
cd /etc/wireguard
[ -f server.key ] || { wg genkey > server.key; wg pubkey < server.key > server.pub; }
IFACE=$(ip -o -4 route show to default | awk '{print $5}' | head -1)

if [ ! -f wg0.conf ]; then
  # clients reach the range VPC only; the bastion is not an internet exit
  {
    echo "[Interface]"
    echo "Address = 10.200.0.1/24"
    echo "ListenPort = 51820"
    echo "PrivateKey = $(cat server.key)"
    echo "PostUp = sysctl -w net.ipv4.ip_forward=1; iptables -t nat -A POSTROUTING -s 10.200.0.0/24 -d 10.0.0.0/16 -o ${IFACE} -j MASQUERADE; iptables -A FORWARD -i wg0 ! -d 10.0.0.0/16 -j DROP; iptables -A FORWARD -i wg0 -j ACCEPT; iptables -A FORWARD -o wg0 -j ACCEPT"
    echo "PostDown = iptables -t nat -D POSTROUTING -s 10.200.0.0/24 -d 10.0.0.0/16 -o ${IFACE} -j MASQUERADE; iptables -D FORWARD -i wg0 ! -d 10.0.0.0/16 -j DROP; iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -j ACCEPT"
  } > wg0.conf
  for i in $(seq 1 "$NUM_CLIENTS"); do
    wg genkey > clients/client$i.key
    wg pubkey < clients/client$i.key > clients/client$i.pub
    wg genpsk > clients/client$i.psk
    {
      echo; echo "[Peer]  # client$i"
      echo "PublicKey = $(cat clients/client$i.pub)"
      echo "PresharedKey = $(cat clients/client$i.psk)"
      echo "AllowedIPs = 10.200.0.$((i+1))/32"
    } >> wg0.conf
    cat > clients/client$i.conf <<CONF
[Interface]
PrivateKey = $(cat clients/client$i.key)
Address = 10.200.0.$((i+1))/32
DNS = 10.0.10.5

[Peer]
PublicKey = $(cat server.pub)
PresharedKey = $(cat clients/client$i.psk)
Endpoint = ${ENDPOINT}:51820
# the whole range VPC; nothing else is routed through the VPN
AllowedIPs = 10.0.0.0/16
PersistentKeepalive = 25
CONF
  done
fi
systemctl enable wg-quick@wg0 >/dev/null 2>&1
systemctl restart wg-quick@wg0
echo "vpn: wg0 $(systemctl is-active wg-quick@wg0), $(ls clients/*.conf | wc -l) client configs, forwarding=$(sysctl -n net.ipv4.ip_forward)"
